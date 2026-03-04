#!/bin/bash

# ==============================================================================
# SCRIPT DE INSTALACIÓN Y VERIFICACIÓN DE BITCOIN CORE (v5 - FIXED & GURU)
# ==============================================================================

set -euo pipefail

# --- VARIABLES ---
BITCOIN_VERSION="30.2"
BITCOIN_USER="bitcoin"
BITCOIN_DATA_DIR="/var/lib/bitcoin"

BASE_URL="https://bitcoincore.org/bin/bitcoin-core-${BITCOIN_VERSION}"
FILE_TAR="bitcoin-${BITCOIN_VERSION}-x86_64-linux-gnu.tar.gz"
FILE_SUMS="SHA256SUMS"
FILE_SIGS="SHA256SUMS.asc"
GUIX_REPO="https://github.com/bitcoin-core/guix.sigs.git"

# Variable para directorio temporal (se define en preparar_entorno)
WORK_DIR=""

# --- COLORES ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log() { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
error() { echo -e "${RED}[ERROR]${NC} $1"; exit 1; }

# --- LIMPIEZA AUTOMÁTICA (TRAP) ---
cleanup() {
    if [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ]; then
        log "Limpiando archivos temporales..."
        rm -rf "$WORK_DIR"
    fi
}
trap cleanup EXIT

# --- FUNCIONES ---

preparar_entorno() {
    log "Solicitando permisos de sudo..."
    sudo -v
    log "Verificando dependencias..."
    sudo apt-get update -qq
    sudo apt-get install -y jq wget gpg git coreutils

    # FIX: Creamos directorio temporal seguro para descargas
    WORK_DIR=$(mktemp -d)
    log "Directorio de trabajo temporal: ${WORK_DIR}"

    if ! id "${BITCOIN_USER}" &>/dev/null; then
        log "Creando usuario de sistema ${BITCOIN_USER}..."
        # FIX: El home del usuario es el directorio de datos (/var/lib/bitcoin)
        sudo useradd -r -m -d "${BITCOIN_DATA_DIR}" -s /bin/bash "${BITCOIN_USER}"
    fi
    
    # Aseguramos permisos en /var/lib/bitcoin
    sudo mkdir -p "${BITCOIN_DATA_DIR}"
    sudo chown "${BITCOIN_USER}:${BITCOIN_USER}" "${BITCOIN_DATA_DIR}"
    sudo chmod 750 "${BITCOIN_DATA_DIR}"
}

descargar_archivos() {
    # FIX: Descargamos en el directorio temporal
    cd "${WORK_DIR}"
    log "Descargando archivos..."

    wget -q --show-progress "${BASE_URL}/${FILE_TAR}"
    wget -q "${BASE_URL}/${FILE_SUMS}"
    wget -q "${BASE_URL}/${FILE_SIGS}"
}

importar_llaves_guix() {
    # FIX: Usamos el directorio temporal para todo el proceso GPG
    cd "${WORK_DIR}"
    
    log "Clonando repositorio Guix (esto puede tardar un poco)..."
    git clone --depth 1 "${GUIX_REPO}" guix.sigs --quiet

    log "Importando llaves GPG a anillo temporal..."
    # FIX: Usamos un GNUPGHOME temporal para no ensuciar el sistema
    export GNUPGHOME="${WORK_DIR}/gpg_keyring"
    mkdir -p "$GNUPGHOME"
    chmod 700 "$GNUPGHOME"

    find "${WORK_DIR}/guix.sigs/builder-keys" -name "*.gpg" -print0 | \
    xargs -0 gpg --import --quiet 2>/dev/null || true
}

verificar_integridad() {
    cd "${WORK_DIR}"
    log "Verificando integridad..."

    # 1. Checksum
    if grep "${FILE_TAR}" "${FILE_SUMS}" | sha256sum -c - --status; then
        log "   [OK] Hash SHA256 verificado."
    else
        error "El Hash del archivo no coincide."
    fi

    # 2. Firmas GPG (Usa el GNUPGHOME temporal definido antes)
    if gpg --verify "${FILE_SIGS}" "${FILE_SUMS}" 2> verify_output.txt; then
         GOOD_SIGS=$(grep -c "Good signature" verify_output.txt || true)
         if [ "$GOOD_SIGS" -gt 0 ]; then
            echo -e "${GREEN}   [OK] Verificación GPG exitosa ($GOOD_SIGS firmas válidas).${NC}"
         else
            cat verify_output.txt
            error "GPG ok, pero sin firmas confiables."
         fi
    else
        cat verify_output.txt
        error "La firma del archivo de sumas es inválida."
    fi
}

instalar_binarios() {
    cd "${WORK_DIR}"
    log "Instalando binarios..."

    tar -xzf "${FILE_TAR}"
    
    # FIX: Ruta dinámica basada en la extracción en temp
    local SOURCE_BIN_DIR="${WORK_DIR}/bitcoin-${BITCOIN_VERSION}/bin"
    
    if [ ! -d "${SOURCE_BIN_DIR}" ]; then
         # Fallback por si la carpeta del tar no tiene la version
         SOURCE_BIN_DIR=$(find "${WORK_DIR}" -type f -name "bitcoind" -printf "%h" | head -n 1)
    fi

    if [ -z "${SOURCE_BIN_DIR}" ] || [ ! -d "${SOURCE_BIN_DIR}" ]; then
        error "No se encontraron los binarios descomprimidos."
    fi

    local BINARIOS=("bitcoind" "bitcoin-cli" "bitcoin-tx" "bitcoin-wallet" "bitcoin-util")
    
    for binario in "${BINARIOS[@]}"; do
        if [ -f "${SOURCE_BIN_DIR}/${binario}" ]; then
            # FIX: Install con sudo explícito
            sudo install -m 750 -o root -g "${BITCOIN_USER}" "${SOURCE_BIN_DIR}/${binario}" "/usr/local/bin/${binario}"
            log " -> [OK] Instalado: ${binario}"
        else
            warn "Binario no encontrado: ${binario}"
        fi
    done
}

configurar_nodo_y_systemd() {
    local CONF_DIR="${BITCOIN_DATA_DIR}"
    log "Configurando Bitcoin Core en ${CONF_DIR}..."
    
    # Crear bitcoin.conf
    sudo -u "${BITCOIN_USER}" bash -c "cat > ${CONF_DIR}/bitcoin.conf" <<EOF
server=1
txindex=1
daemon=0

[main]
rpcbind=127.0.0.1
rpcport=8332
dbcache=450

[test]
rpcbind=127.0.0.1
rpcport=18332
dbcache=450

[regtest]
rpcbind=127.0.0.1
rpcport=18443
rpcallowip=127.0.0.1
fallbackfee=0.0001
EOF
    sudo chmod 640 "${CONF_DIR}/bitcoin.conf"

    log "Creando servicio Systemd..."
    sudo bash -c "cat > /etc/systemd/system/bitcoind@.service" <<EOF
[Unit]
Description=Bitcoin Core Daemon (Chain: %i)
After=network.target

[Service]
User=${BITCOIN_USER}
Group=${BITCOIN_USER}
Type=simple
ExecStart=/usr/local/bin/bitcoind -chain=%i -conf=${BITCOIN_DATA_DIR}/bitcoin.conf -datadir=${BITCOIN_DATA_DIR}

# Hardening
ProtectHome=true
ProtectSystem=full
PrivateTmp=true
NoNewPrivileges=true
PrivateDevices=true
MemoryDenyWriteExecute=true

Restart=on-failure
TimeoutStopSec=300

[Install]
WantedBy=multi-user.target
EOF

    sudo systemctl daemon-reload
    log "Instalación completada. Ejecuta: sudo systemctl start bitcoind@regtest"
}

# --- EJECUCIÓN ---
preparar_entorno
descargar_archivos
importar_llaves_guix
verificar_integridad
instalar_binarios
configurar_nodo_y_systemd
