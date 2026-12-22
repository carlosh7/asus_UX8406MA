#!/bin/bash
# ============================================================================
# test-daemon.sh — banco del demonio en C (ronda 12, B9 + mejora 6)
#
# Defectos que cubre:
#   - si no se podía leer /sys/bus/usb/devices, el demonio creía que el teclado
#     se había quitado y cambiaba de pantalla sin motivo (B9);
#   - `status` respondía "Attached" ante ese mismo error;
#   - el respaldo de la pantalla principal elegía la primera retroiluminación
#     "raw", y asus_screenpad (la luz del teclado) también es "raw";
#   - la ruta de la config mandaba aunque ya no existiera (kernel renombrado).
# Compila el demonio con avisos estrictos y lo corre con sysfs simulado
# (ZB_USB_DEVICES, ZB_BACKLIGHT_DIR, ZB_DAEMON_CONF). Nada toca el sistema.
# Uso: ./test-daemon.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

SRC="$(cd ../daemon && pwd)/src/main.c"
PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}

T="$(mktemp -d)"
PID=0
parar() { [ "$PID" -gt 0 ] && kill -TERM "$PID" 2>/dev/null; wait "$PID" 2>/dev/null; PID=0; }   # nunca «kill 0»: mataría al grupo entero
trap 'parar; rm -rf "$T"' EXIT

BIN="$T/zenbook-duo"
# --- 0: compila limpio, con el analizador de GCC ---------------------------------------------
avisos=$(gcc -Wall -Wextra -Wshadow -Wformat=2 -fanalyzer -D_FORTIFY_SOURCE=3 -O2 -o "$BIN" "$SRC" 2>&1); rc=$?
check "0 compila" "0" "$rc"
check "0 sin ningún aviso del compilador" "" "$avisos"
[ "$rc" -eq 0 ] || { echo "RESULTADO: $PASS PASS, $FAIL FAIL (no se pudo compilar)"; exit 1; }

mkdir -p "$T/bin" "$T/bl" "$T/usb"
# dobles de los ayudantes que lanza el demonio: solo dejan rastro
printf '#!/bin/sh\necho "duo $*" >> %s/llamadas.log\n' "$T" > "$T/bin/duo"
printf '#!/bin/sh\necho "touch-remap.sh $*" >> %s/llamadas.log\n' "$T" > "$T/bin/touch-remap.sh"
chmod +x "$T/bin/"*

pantalla() { mkdir -p "$T/bl/$1"; echo raw > "$T/bl/$1/type"; echo "$2" > "$T/bl/$1/brightness"; }
conf() { printf 'auto_display=1\nauto_brightness=1\npoll_interval=1\n%s\n' "$1" > "$T/conf"; }
teclado() { mkdir -p "$T/usb/1-3"; echo 0b05 > "$T/usb/1-3/idVendor"; echo "${1:-1b2c}" > "$T/usb/1-3/idProduct"; }
brillo() { cat "$T/bl/$1/brightness" 2>/dev/null || echo "?"; }
cuenta() { if [ -e "$2" ]; then grep -c -- "$1" "$2"; else echo 0; fi; }
run() {       # run <orden…> → código de salida; salida en $T/out. Siempre con sysfs simulado
    env PATH="$T/bin:/usr/bin:/bin" ZB_USB_DEVICES="${USB:-$T/usb}" \
        ZB_BACKLIGHT_DIR="$T/bl" ZB_DAEMON_CONF="${CONF:-$T/conf}" "$BIN" "$@" > "$T/out" 2>&1
    echo $?
}
espera() {    # espera <n> <archivo> → sí/no (el archivo alcanzó n líneas a tiempo)
    local i
    for i in $(seq 1 160); do
        [ -e "$2" ] && [ "$(wc -l < "$2")" -ge "$1" ] && { echo sí; return; }
        sleep 0.05
    done
    echo no
}
REAL_ANTES=$(cat /sys/class/backlight/*/brightness 2>/dev/null | tr '\n' ' ')
DAEMONES_ANTES=$(pgrep -c -x zenbook-duo)

# --- A: status ya no confunde "no pude mirar" con "conectado" --------------------------------
rm -rf "$T/usb"; mkdir -p "$T/usb"; conf ""
run status > /dev/null
check "A1 sin teclado: Not found" "Keyboard USB: Not found" "$(grep '^Keyboard USB' "$T/out")"
USB="$T/usb-que-no-existe" run status > /dev/null
check "A2 sin poder leer: Unknown (antes decía Attached)" "Keyboard USB: Unknown (cannot read USB devices)" "$(grep '^Keyboard USB' "$T/out")"
check "A2 y avisa en el diario" "sí" "$(grep -q 'WARNING: no se puede leer' "$T/out" && echo sí || echo no)"
teclado; run status > /dev/null
check "A3 teclado conectado: Attached" "Keyboard USB: Attached" "$(grep '^Keyboard USB' "$T/out")"
teclado ffff; run status > /dev/null
check "A4 otro dispositivo ASUS: Not found" "Keyboard USB: Not found" "$(grep '^Keyboard USB' "$T/out")"

# --- B: el bucle del demonio no cambia de pantalla si no puede mirar --------------------------
rm -rf "$T/usb"; mkdir -p "$T/usb"; conf ""
pantalla asus_screenpad 3; pantalla card1-eDP-2-backlight 51; pantalla intel_backlight 200
rm -f "$T/llamadas.log"
env PATH="$T/bin:/usr/bin:/bin" ZB_USB_DEVICES="$T/usb-que-no-existe" \
    ZB_BACKLIGHT_DIR="$T/bl" ZB_DAEMON_CONF="$T/conf" "$BIN" daemon > "$T/out" 2>&1 &
PID=$!
sleep 2.5; parar
check "B1 sin poder mirar: no cree que el teclado se quitó" "0" "$(grep -c -E 'Keyboard (detached|attached)' "$T/out")"
check "B1 no lanza ningún cambio de pantalla" "0" "$(cuenta . "$T/llamadas.log")"
check "B1 avisa del fallo de lectura" "1" "$(grep -c 'WARNING: no se puede leer' "$T/out")"
check "B1 sigue vivo hasta que lo paran" "sí" "$(grep -q 'Daemon stopped' "$T/out" && echo sí || echo no)"

# --- B2: conectar y desconectar de verdad → cambia de pantalla, en orden ----------------------
conf ""
( sleep 0.4; teclado; sleep 1.4; rm -rf "$T/usb/1-3" ) &
env PATH="$T/bin:/usr/bin:/bin" ZB_USB_DEVICES="$T/usb" \
    ZB_BACKLIGHT_DIR="$T/bl" ZB_DAEMON_CONF="$T/conf" "$BIN" daemon > "$T/out" 2>&1 &
PID=$!
check "B2 reaccionó a los tres estados" "sí" "$(espera 6 "$T/llamadas.log")"
parar
check "B2 primero ambas pantallas, luego solo arriba, luego ambas" "duo both|touch-remap.sh|duo top|touch-remap.sh|duo both|touch-remap.sh" "$(sed 's/ *$//' "$T/llamadas.log" | tr '\n' '|' | sed 's/|$//')"
check "B2 no arrastró un falso cambio por error de lectura" "0" "$(grep -c 'WARNING: no se puede leer' "$T/out")"

# --- C: la pantalla principal se detecta sin elegir asus_screenpad ----------------------------
rm -rf "$T/bl"; mkdir -p "$T/bl"
pantalla asus_screenpad 3; pantalla card1-eDP-2-backlight 51; pantalla card0-eDP-1-backlight 90
conf "brightness_main=$T/bl/intel_backlight/brightness   # ruta del día que se escribió"
run status > /dev/null
check "C1 config vieja (ruta inexistente): usa la detectada" "sí" "$(grep -q "brightness_main de la config no existe.*; usando $T/bl/card0-eDP-1-backlight/brightness" "$T/out" && echo sí || echo no)"
check "C1 queda en la config cargada" "sí" "$(grep -q "main=$T/bl/card0-eDP-1-backlight/brightness" "$T/out" && echo sí || echo no)"
run brightness > /dev/null
check "C2 sincroniza desde la detectada" "90" "$(brillo card1-eDP-2-backlight)"
check "C2 sin tocar asus_screenpad" "3" "$(brillo asus_screenpad)"
conf "brightness_main=$T/bl/card0-eDP-1-backlight/brightness"
run brightness > /dev/null
check "C2 ni al revés (la principal no se toca)" "90" "$(brillo card0-eDP-1-backlight)"

rm -rf "$T/bl"; mkdir -p "$T/bl"
pantalla asus_screenpad 3; pantalla card1-eDP-2-backlight 51
conf "brightness_main=$T/bl/intel_backlight/brightness"
run status > /dev/null
check "C3 sin ninguna pantalla principal: no inventa una (se queda con la de la config)" "sí" "$(grep -q "main=$T/bl/intel_backlight/brightness" "$T/out" && echo sí || echo no)"
run brightness > /dev/null
check "C3 y no escribe en la de abajo" "51" "$(brillo card1-eDP-2-backlight)"
check "C3 ni en asus_screenpad" "3" "$(brillo asus_screenpad)"

rm -rf "$T/bl"; mkdir -p "$T/bl"
pantalla asus_screenpad 3; pantalla card1-eDP-2-backlight 51; pantalla card0-eDP-1-backlight 90
CONF="$T/conf-que-no-existe" run status > /dev/null
check "C4 sin archivo de config: detecta la principal" "sí" "$(grep -q 'Config file not found' "$T/out" && grep -q "main=$T/bl/card0-eDP-1-backlight/brightness" "$T/out" && echo sí || echo no)"

rm -rf "$T/bl"; mkdir -p "$T/bl"
pantalla asus_screenpad 3; pantalla card1-eDP-2-backlight 51; pantalla intel_backlight 200; pantalla card0-eDP-1-backlight 90
conf "brightness_main=$T/bl/intel_backlight/brightness"
run status > /dev/null
check "C5 con ruta válida: la config manda sobre la detección" "sí" "$(grep -q "main=$T/bl/intel_backlight/brightness" "$T/out" && echo sí || echo no)"

rm -rf "$T/bl"; mkdir -p "$T/bl"
pantalla asus_screenpad 3; pantalla card1-eDP-2-backlight 51; pantalla acpi_video0 70
CONF="$T/conf-que-no-existe" run status > /dev/null
check "C6 rescate: otra «raw», nunca asus_screenpad" "sí" "$(grep -q "main=$T/bl/acpi_video0/brightness" "$T/out" && echo sí || echo no)"

# --- D: el sistema real no se tocó -------------------------------------------------------------
check "D brillo real intacto" "$REAL_ANTES" "$(cat /sys/class/backlight/*/brightness 2>/dev/null | tr '\n' ' ')"
check "D el demonio del sistema sigue como estaba" "$DAEMONES_ANTES" "$(pgrep -c -x zenbook-duo)"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
