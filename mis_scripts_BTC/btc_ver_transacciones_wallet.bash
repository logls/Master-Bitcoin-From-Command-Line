#!/bin/bash

# Termina el script si hay errores o variables no definidas
set -euo pipefail

# --- CONFIGURACIÓN ---
BCLI_CMD="bitcoin-cli -regtest"

# --- ESTILOS VISUALES ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# --- VALIDACIONES INICIALES ---
if ! command -v jq &> /dev/null; then
    echo -e "${RED}[ERROR] jq no está instalado. Es necesario para procesar el JSON.${NC}"
    exit 1
fi

WALLETS_CARGADAS=$($BCLI_CMD listwallets 2>/dev/null || echo "ERROR_NODO")

if [ "$WALLETS_CARGADAS" == "ERROR_NODO" ]; then
    echo -e "${RED}[ERROR] No se pudo contactar con el nodo Bitcoin. ¿Está bitcoind en ejecución?${NC}"
    exit 1
fi

if [ $# -eq 0 ]; then
    echo -e "${RED}[ERROR] Debes especificar el nombre de la wallet a auditar.${NC}"
    echo -e "${YELLOW}Uso: $0 <nombre_wallet>${NC}"
    echo -e "${BLUE}Wallets cargadas actualmente en el nodo:${NC}"
    echo "$WALLETS_CARGADAS" | jq -r '.[] | " - \((.))"'
    exit 1
fi

WALLET_TARGET="$1"

WALLET_EXISTE=$(echo "$WALLETS_CARGADAS" | jq -r --arg w "$WALLET_TARGET" 'index($w)')

if [ "$WALLET_EXISTE" == "null" ]; then
    echo -e "${RED}[ERROR] La wallet '$WALLET_TARGET' no está cargada en el nodo.${NC}"
    echo -e "${BLUE}Wallets disponibles:${NC}"
    echo "$WALLETS_CARGADAS" | jq -r '.[] | " - \((.))"'
    exit 1
fi

# --- EJECUCIÓN PRINCIPAL ---
echo -e "${GREEN}[OK] Generando reporte de Mempool para la wallet: $WALLET_TARGET${NC}"
echo -e "${BLUE}----------------------------------------------------------------------${NC}"

# Ejecutamos la consulta con sintaxis jq
$BCLI_CMD -rpcwallet="$WALLET_TARGET" listtransactions "*" 1000 0 true | jq '
  map(select(.confirmations == 0)) | 
  .[] | 
  {
    "1_Identificador (txid)": "\(.txid) -> (El recibo único de la transacción en la red)",
    "2_Direccion_Destino (address)": "\(.address // "Interna/Desconocida")",
    "3_Etiqueta (label)": "\(.label // "Sin etiqueta") -> (Nombre local asignado a la dirección)",
    "4_Tipo_Operacion (category)": (if .category == "send" then "ENVÍO -> (Salida de fondos de esta wallet)" elif .category == "receive" then "RECEPCIÓN -> (Entrada de fondos a esta wallet)" else .category end),
    "5_Fecha_Creacion (time)": "\(.time) (\(.time | strftime("%Y-%m-%d %H:%M:%S")))",
    "6_Monto_BTC (amount)": "\(.amount) BTC -> (Cantidad transferida sin contar la comisión)",
    "7_Comision_BTC (fee)": (if .fee == null then "0 BTC -> (Las recepciones no deducen comisión de tu wallet)" else "\(.fee * -1) BTC -> (Lo que pagaste a los mineros)" end),
    "8_Permite_RBF (bip125-replaceable)": (if .["bip125-replaceable"] == "yes" then "SÍ -> (Sysadmin: Puedes subir la comisión si se atasca)" elif .["bip125-replaceable"] == "no" then "NO -> (Sysadmin: No puedes modificarla, dependes de CPFP)" else "DESCONOCIDO" end)
  }
'
