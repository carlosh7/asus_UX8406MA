#!/bin/bash
# ============================================================================
# test-adaptive-brightness-paths.sh — brillo adaptativo cuando el kernel cambia
# de opinión (ronda 12, M8 + mejora 6)
#
# Antes el servicio resolvía UNA vez, al arrancar, la ruta del sensor de luz y
# la de la pantalla principal, con nombres fijos. Si el controlador tardaba en
# aparecer o el kernel renombraba la retroiluminación, se quedaba mudo todo el
# arranque sin decir una sola línea. Sysfs simulado en una carpeta temporal.
# Uso: ./test-adaptive-brightness-paths.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

SCRIPT="$(pwd)/adaptive-brightness.sh"
PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}

BASE="$(mktemp -d)"
PID=0
parar() { [ "$PID" -gt 0 ] && kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null; PID=0; }   # nunca «kill 0»: mataría al grupo entero
trap 'parar; rm -rf "$BASE"' EXIT

nuevo() {       # carpeta limpia con sysfs simulado
    parar
    rm -rf "$BASE"; mkdir -p "$BASE/bl" "$BASE/iio"
    BL="$BASE/bl"; IIO="$BASE/iio"; LOG="$BASE/log"
}
pantalla() {    # pantalla <nombre> <brillo>
    mkdir -p "$BL/$1"; echo "$2" > "$BL/$1/brightness"; echo 400 > "$BL/$1/max_brightness"
}
sensor() {      # sensor <lux>
    mkdir -p "$IIO/iio:device3"; echo "$1" > "$IIO/iio:device3/in_illuminance_raw"
}
arranca() {     # arranca [VAR=valor…] → pone el servicio en marcha con sysfs simulado
    env -u ZB_ALS_PATH -u ZB_BRIGHTNESS_PATH -u ZB_MAX_BRIGHTNESS PATH="/usr/bin:/bin" \
        ZB_BACKLIGHT_DIR="$BL" ZB_IIO_DIR="$IIO" ZB_DUO_CONF="$BASE/conf" ZB_LOG_FILE="$LOG" \
        ZB_CHECK_INTERVAL=0.05 ZB_EMA_DEN=1 ZB_ADAPT_MIN_SEC=0 ZB_BACKLIGHT_WAIT=0.2 "$@" \
        bash "$SCRIPT" > "$BASE/out" 2>&1 &
    PID=$!
}
espera() {      # espera <patrón> <archivo> [segundos] → sí/no (apareció a tiempo)
    local i
    for i in $(seq 1 $((${3:-5} * 20))); do
        [ -e "$2" ] && grep -q -- "$1" "$2" && { echo sí; return; }
        sleep 0.05
    done
    echo no
}
cuenta() {      # cuenta <patrón> <archivo> → coincidencias (archivo ausente = 0)
    if [ -e "$2" ]; then grep -c -- "$1" "$2"; else echo 0; fi
}
brillo() { cat "$1/brightness" 2>/dev/null || echo "?"; }
vivo() { kill -0 "$PID" 2>/dev/null && echo sí || echo no; }

# Nota: con luz constante desde el arranque el servicio no toca el brillo (es su
# diseño: parte del valor de arranque y solo actúa ante un cambio de luz real).
# Por eso cada caso cambia la luz después de arrancar: ventana → oscuro = 6% = 24.
oscuro() { sensor 272; }

# --- 1: el kernel renombró la pantalla principal (como ya hizo con la de abajo) ------------
nuevo; pantalla asus_screenpad 300; pantalla card1-eDP-2-backlight 51; pantalla card0-eDP-1-backlight 32
sensor 540319
arranca
check "1 arranca con el nombre nuevo" "sí" "$(espera 'v3 started' "$LOG")"
check "1 usa el panel eDP-1 renombrado" "sí" "$(grep -q "pantalla=$BL/card0-eDP-1-backlight/brightness" "$LOG" && echo sí || echo no)"
check "1 sin cambio de luz no toca el brillo" "32" "$(sleep 0.4; brillo "$BL/card0-eDP-1-backlight")"
oscuro
check "1 cambia la luz → adapta en el panel renombrado" "24" "$(espera 'Brightness: 32 -> 24' "$LOG" >/dev/null; brillo "$BL/card0-eDP-1-backlight")"
check "1 nunca toca asus_screenpad" "300" "$(brillo "$BL/asus_screenpad")"
check "1 nunca toca la pantalla de abajo" "51" "$(brillo "$BL/card1-eDP-2-backlight")"

# --- 2: la pantalla principal tarda en aparecer → espera en vez de morir -------------------
nuevo; pantalla asus_screenpad 300; pantalla card1-eDP-2-backlight 51
sensor 540319
arranca
check "2 avisa que no la encuentra" "sí" "$(espera 'retroiluminación principal no encontrada' "$LOG")"
check "2 sigue esperando (no arrancó a ciegas)" "0" "$(cuenta 'v3 started' "$LOG")"
pantalla card0-eDP-1-backlight 32
check "2 aparece → arranca" "sí" "$(espera 'v3 started' "$LOG")"
oscuro
check "2 y adapta el brillo" "24" "$(espera 'Brightness: 32 -> 24' "$LOG" >/dev/null; brillo "$BL/card0-eDP-1-backlight")"

# --- 3: el sensor de luz tarda → sin él no hace nada; al aparecer, se pone a trabajar ------
nuevo; pantalla intel_backlight 32; pantalla card1-eDP-2-backlight 51
arranca
check "3 arranca igual (sin sensor no muere)" "sí" "$(espera 'v3 started' "$LOG")"
check "3 avisa del sensor ausente (en el primer ciclo)" "sí" "$(espera 'sensor de luz (in_illuminance_raw) no encontrado' "$LOG")"
check "3 sin sensor no cambia el brillo" "32" "$(sleep 0.6; brillo "$BL/intel_backlight")"
sensor 540319
check "3 al aparecer el sensor lo registra" "sí" "$(espera 'sensor de luz: ' "$LOG")"
check "3 y adapta el brillo" "400" "$(espera 'Brightness: 32 -> 400' "$LOG" >/dev/null; brillo "$BL/intel_backlight")"

# --- 4: el sensor nunca aparece → aviso espaciado, no un chorro cada 5 s -------------------
nuevo; pantalla intel_backlight 32
arranca ZB_CHECK_INTERVAL=0.01
check "4 avisa la primera vez" "sí" "$(espera 'no encontrado' "$LOG")"
sleep 3
n=$(cuenta 'no encontrado' "$LOG")
check "4 tras ~300 ciclos: pocos avisos (obtuvo $n)" "sí" "$([ "$n" -ge 1 ] && [ "$n" -le 4 ] && echo sí || echo no)"
check "4 y sigue vivo" "sí" "$(vivo)"

# --- 5: la pantalla no deja escribir → error honesto, sin inventar que ajustó --------------
nuevo; pantalla intel_backlight 32; sensor 540319
chmod 444 "$BL/intel_backlight/brightness"
arranca
espera 'v3 started' "$LOG" >/dev/null; oscuro
check "5 avisa de que no pudo escribir" "sí" "$(espera 'no se pudo escribir el brillo' "$LOG")"
check "5 el brillo sigue igual" "32" "$(brillo "$BL/intel_backlight")"
sleep 0.6
check "5 el aviso no se repite cada ciclo" "1" "$(cuenta 'no se pudo escribir el brillo' "$LOG")"
check "5 no lo confunde con un ajuste manual del usuario" "0" "$(cuenta 'MANUAL:' "$LOG")"
check "5 y sigue vivo" "sí" "$(vivo)"

# --- 6: la config del demonio manda sobre la búsqueda automática -----------------------------
nuevo; pantalla intel_backlight 32; pantalla card0-eDP-1-backlight 10; sensor 540319
printf 'battery_limit=80\nbrightness_main=%s   # nota\n' "$BL/intel_backlight/brightness" > "$BASE/conf"
arranca
check "6 usa la pantalla de la config" "sí" "$(espera "pantalla=$BL/intel_backlight/brightness" "$LOG")"
oscuro
check "6 adapta esa, no la otra" "24" "$(espera 'Brightness: 32 -> 24' "$LOG" >/dev/null; brillo "$BL/intel_backlight")"
check "6 la otra queda igual" "10" "$(brillo "$BL/card0-eDP-1-backlight")"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
