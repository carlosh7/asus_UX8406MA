#!/bin/bash
# ============================================================================
# Zenbook Duo - Suspend/Resume Keyboard Backlight Hook
# Turns on keyboard backlight after resume from suspend
#
# Ronda 12 (B5): el teclado también existe por Bluetooth. Antes solo valía el
# USB: desprendido del cuerpo no se le encendía la luz al despertar. Y por
# Bluetooth tarda unos segundos en volver, así que se espera a que aparezca.
# Rutas sobre-escribibles por entorno (ZB_*) para el banco de pruebas.
# ============================================================================

BK_SCRIPT="${ZB_BK_SCRIPT:-/usr/local/bin/bk.py}"
STATE_FILE="${ZB_STATE_FILE:-/var/lib/zenbook-duo/kb-backlight.state}"
LOG_FILE="${ZB_LOG_FILE:-/var/log/zenbook-kb-backlight.log}"
IIO_DIR="${ZB_IIO_DIR:-/sys/bus/iio/devices}"
HID_DEVICES_DIR="${ZB_HID_DEVICES_DIR:-/sys/bus/hid/devices}"
RESUME_WAIT="${ZB_RESUME_WAIT:-1}"                 # pausa inicial tras despertar (s)
RESUME_RETRY_MAX="${ZB_RESUME_RETRY_MAX:-10}"      # cuántos intentos más esperando al teclado (~1 s cada uno)
RESUME_RETRY_SLEEP="${ZB_RESUME_RETRY_SLEEP:-1}"   # pausa entre intentos (s)
ALS_PATH=$(ls "$IIO_DIR"/iio:device*/in_illuminance_raw 2>/dev/null | head -n 1)

log() {
    echo "[$(date '+%H:%M:%S')] $*" >> "$LOG_FILE" 2>/dev/null
}

# Get ambient light level
get_light_level() {
    if [ -n "$ALS_PATH" ] && [ -f "$ALS_PATH" ]; then
        lux=$(cat "$ALS_PATH" 2>/dev/null || echo "0")
        if [ "$lux" -gt 15000 ] 2>/dev/null; then
            echo "1"
        elif [ "$lux" -gt 5000 ] 2>/dev/null; then
            echo "2"
        else
            echo "3"
        fi
    else
        echo "2"
    fi
}

# Check if keyboard is attached: por USB (acoplado al cuerpo) o por Bluetooth
# (bus HID 0005, ASUS 0b05:1b2d, la misma identidad de la regla udev del teclado)
keyboard_attached() {
    lsusb 2>/dev/null | grep -q "0b05:1b2c" && return 0
    local uevent
    for uevent in "$HID_DEVICES_DIR"/*/uevent; do
        if [ -r "$uevent" ] && grep -q "^HID_ID=0005:00000B05:00001B2D" "$uevent" 2>/dev/null; then
            return 0
        fi
    done
    return 1
}

case "$1" in
    post)
        # After resume - turn on keyboard backlight. Espera a que el teclado
        # vuelva (USB o Bluetooth), sin pasarse del máximo.
        sleep "$RESUME_WAIT"
        tries=0
        until keyboard_attached || [ "$tries" -ge "$RESUME_RETRY_MAX" ]; do
            sleep "$RESUME_RETRY_SLEEP"; tries=$((tries + 1))
        done
        if keyboard_attached; then
            level=$(get_light_level)
            # Solo se anota si de verdad se aplicó (antes quedaba "nivel N"
            # aunque la orden hubiera fallado)
            if python3 "$BK_SCRIPT" "$level" 2>/dev/null; then
                mkdir -p "$(dirname "$STATE_FILE")" 2>/dev/null
                echo "$level" > "$STATE_FILE"
                log "Resume: backlight set to $level (teclado de vuelta tras $tries intento(s) de espera)"
            else
                log "ERROR: Resume: no se pudo encender la luz del teclado (nivel $level)"
            fi
        else
            log "Resume: teclado no detectado (ni USB ni Bluetooth) tras $tries intento(s) — luz sin tocar"
        fi
        ;;
    pre)
        # Before suspend - turn off keyboard backlight
        if python3 "$BK_SCRIPT" 0 2>/dev/null; then
            mkdir -p "$(dirname "$STATE_FILE")" 2>/dev/null
            echo "0" > "$STATE_FILE"
            log "Suspend: backlight off"
        else
            log "ERROR: Suspend: no se pudo apagar la luz del teclado"
        fi
        ;;
esac
