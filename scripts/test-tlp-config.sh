#!/bin/bash
# ============================================================================
# test-tlp-config.sh — la plantilla TLP del repo no lleva claves inventadas
# (ronda 12, M7)
#
# La plantilla tenía dos claves que TLP 1.8 no conoce (USB_EXCLUDE_BT y
# BT_PWR_ON_*): las ignoraba en silencio, así que el «ajuste» no ajustaba nada.
# Aquí se comprueba, contra la lista de claves válidas de la versión de TLP
# instalada (defaults.conf), que toda clave del repo exista, y que teclado y
# Bluetooth estén en la lista de excepciones. Solo lectura.
# Uso: ./test-tlp-config.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

CONF="$(cd .. && pwd)/config/tlp/01-zenbook.conf"
DEFAULTS="${ZB_TLP_DEFAULTS:-/usr/share/tlp/defaults.conf}"
PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}
valor() { sed -n "s/^$1=\"\{0,1\}\([^\"#]*\)\"\{0,1\}[[:space:]]*\(#.*\)\{0,1\}$/\1/p" "$CONF" | head -1 | sed 's/[[:space:]]*$//'; }

# valida <CLAVE>: existe para la versión de TLP instalada. Vale si aparece en
# defaults.conf, si el código de TLP la usa o si es destino de un renombre.
valida() {
    local k="$1"
    command grep -q -E "^${k}=" "$DEFAULTS" && return 0
    # shellcheck disable=SC2086  # varias carpetas, una por argumento
    command grep -r -q -- "$k" $TLP_CODE 2>/dev/null && return 0
    command grep -q -E "[[:space:]]${k}\$" "$RENAMES" 2>/dev/null && return 0
    return 1
}

if [ ! -r "$DEFAULTS" ]; then
    echo "AVISO: no hay TLP instalado (falta $DEFAULTS); solo se comprueba la lista de excepciones"
    DEFAULTS=""
else
    TLP_CODE="$(dirname "$DEFAULTS")/func.d $(dirname "$DEFAULTS")/tlp-func-base /usr/sbin/tlp"
    [ -d /usr/lib/tlp ] && TLP_CODE="$TLP_CODE /usr/lib/tlp"
    RENAMES="$(dirname "$DEFAULTS")/rename.conf"
fi

# --- 1: toda clave de la plantilla existe en esta versión de TLP -----------------------------
if [ -n "$DEFAULTS" ]; then
    desconocidas=""
    while IFS= read -r clave; do
        [ -n "$clave" ] || continue
        valida "$clave" || desconocidas="$desconocidas $clave"
    done < <(sed -n 's/^\([A-Z][A-Z0-9_]*\)=.*/\1/p' "$CONF")
    check "1 ninguna clave inventada ni renombrada" "" "$desconocidas"
    check "1 la clave del Bluetooth es la que TLP entiende" "sí" \
        "$(command grep -q '^USB_EXCLUDE_BTUSB=' "$CONF" && command grep -q '^USB_EXCLUDE_BTUSB=' "$DEFAULTS" && echo sí || echo no)"
else
    check "1 sin TLP instalado: sin claves del tipo viejo" "no" "$(command grep -q -E '^(USB_EXCLUDE_BT|BT_PWR_ON_)' "$CONF" && echo sí || echo no)"
fi
# El lector de TLP solo acepta nombres en MAYÚSCULAS: una clave con minúsculas
# (WiFi_PWR_ON_*) se salta en silencio
check "1 ninguna clave con minúsculas" "" "$(sed -n '/^[A-Z][A-Za-z0-9_]*=/p' "$CONF" | command grep -v -E '^[A-Z][A-Z0-9_]*=' | tr '\n' ' ')"
check "1 WiFi con el nombre que TLP lee" "sí" "$(command grep -q '^WIFI_PWR_ON_BAT=' "$CONF" && echo sí || echo no)"

# --- 2: teclado y Bluetooth fuera del autosuspend -------------------------------------------
lista=$(valor USB_DENYLIST)
for id in 0b05:1b2c 8087:0033; do
    check "2 $id en USB_DENYLIST" "sí" "$(echo " $lista " | command grep -q " $id " && echo sí || echo no)"
done
check "2 la NIC USB sigue en la lista" "sí" "$(echo " $lista " | command grep -q ' 0b95:1790 ' && echo sí || echo no)"
check "2 USB_EXCLUDE_BTUSB=1" "1" "$(valor USB_EXCLUDE_BTUSB)"
check "2 el autosuspend general sigue activo" "1" "$(valor USB_AUTOSUSPEND)"
check "2 los IDs coinciden con la regla udev del repo" "sí" \
    "$(command grep -q 'idVendor}=="0b05", ATTR{idProduct}=="1b2c"' ../config/udev/50-usb-power-management.rules \
      && command grep -q 'idVendor}=="8087", ATTR{idProduct}=="0033"' ../config/udev/50-usb-power-management.rules && echo sí || echo no)"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
