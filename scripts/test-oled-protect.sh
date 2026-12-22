#!/bin/bash
# ============================================================================
# test-oled-protect.sh — banco de oled-protect.sh (sin root, sin sesión real)
#
# ronda 12 (B2): oled-protect llamaba a un método dbus que NO existe
# (SetIdletime) y anunciaba ajustes que nadie aplicaba; además sudo -u vacía
# el entorno y los gsettings se perdían. Este banco comprueba con stubs:
#   1. se emite el ajuste real `idle-delay uint32 300` y sale 0
#   2. si gsettings falla, el script lo dice y sale con código ≠ 0
#   3. sin bus de sesión disponible, error claro y salida ≠ 0
#   4. --dry-run imprime las órdenes sin ejecutar nada
#
# Stubs por PATH: gsettings (registra o falla), id (para el caso sin bus).
# El socket del bus se fabrica con python3 (bind de socket Unix, sin servidor).
# Uso: ./test-oled-protect.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

SCRIPT="$(pwd)/oled-protect.sh"
PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}

fake_bus() { # $1=directorio → crea un socket Unix pasivo "$1/bus"
    mkdir -p "$1"
    rm -f "$1/bus"
    python3 -c "import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])" "$1/bus"
}

make_gsettings() { # $1=sandbox | $2=exit_code del stub
    printf '#!/bin/bash\necho "gsettings $*" >> "%s/gsettings.log"\nexit %s\n' "$1" "$2" > "$1/bin/gsettings"
    chmod +x "$1/bin/gsettings"
}

# --- 1: gsettings OK → emite idle-delay 300 y sale 0 ---------------------------
t="$(mktemp -d)"; mkdir -p "$t/bin"; fake_bus "$t/xdg"
make_gsettings "$t" 0
env OLED_PROTECT_LOG="$t/oled.log" XDG_RUNTIME_DIR="$t/xdg" PATH="$t/bin:$PATH" \
    bash "$SCRIPT" > "$t/out.log" 2>&1
RC=$?
check "1 exit 0 con gsettings OK" "0" "$RC"
check "1 emite idle-delay uint32 300" "yes" "$(grep -q 'gsettings set org.gnome.desktop.session idle-delay uint32 300' "$t/gsettings.log" && echo yes || echo no)"
check "1 no llama a dbus-send SetIdletime" "no" "$(grep -q 'SetIdletime\|dbus-send' "$t/gsettings.log" "$t/out.log" 2>/dev/null && echo yes || echo no)"
check "1 el log dice Idle delay set to 300s" "yes" "$(grep -q 'Idle delay set to 300s' "$t/oled.log" && echo yes || echo no)"
rm -rf "$t"

# --- 2: gsettings falla → el script lo dice y sale ≠ 0 --------------------------
t="$(mktemp -d)"; mkdir -p "$t/bin"; fake_bus "$t/xdg"
make_gsettings "$t" 1
env OLED_PROTECT_LOG="$t/oled.log" XDG_RUNTIME_DIR="$t/xdg" PATH="$t/bin:$PATH" \
    bash "$SCRIPT" > "$t/out.log" 2>&1
RC=$?
check "2 exit ≠ 0 con gsettings fallando" "no" "$([ "$RC" -eq 0 ] && echo yes || echo no)"
check "2 avisa del fallo" "yes" "$(grep -qi 'FAILED\|falló\|FALLO' "$t/out.log" "$t/oled.log" && echo yes || echo no)"
rm -rf "$t"

# --- 3: sin bus de sesión → error claro y exit ≠ 0 ------------------------------
t="$(mktemp -d)"; mkdir -p "$t/bin"
make_gsettings "$t" 0
# `id` simulado: deriva un /run/user/29999 sin bus, para que no dependa del host
printf '#!/bin/bash\necho 29999\n' > "$t/bin/id"; chmod +x "$t/bin/id"
mkdir -p "$t/empty-xdg"
env OLED_PROTECT_LOG="$t/oled.log" XDG_RUNTIME_DIR="$t/empty-xdg" PATH="$t/bin:$PATH" \
    bash "$SCRIPT" > "$t/out.log" 2>&1
RC=$?
check "3 exit ≠ 0 sin bus" "no" "$([ "$RC" -eq 0 ] && echo yes || echo no)"
check "3 mensaje de bus ausente" "yes" "$(grep -q 'bus de sesión' "$t/out.log" && echo yes || echo no)"
check "3 no emite ningún gsettings" "no" "$([ -e "$t/gsettings.log" ] && echo yes || echo no)"
rm -rf "$t"

# --- 4: --dry-run imprime las órdenes sin ejecutar nada --------------------------
t="$(mktemp -d)"; mkdir -p "$t/bin"; fake_bus "$t/xdg"
make_gsettings "$t" 0
DRYOUT=$(env OLED_PROTECT_LOG="$t/oled.dry.log" XDG_RUNTIME_DIR="$t/xdg" PATH="$t/bin:$PATH" \
    bash "$SCRIPT" --dry-run 2>&1)
RC=$?
check "4 dry-run exit 0" "0" "$RC"
check "4 dry-run imprime idle-delay 300" "yes" "$(printf '%s\n' "$DRYOUT" | grep -q 'DRY-RUN: gsettings set org.gnome.desktop.session idle-delay uint32 300' && echo yes || echo no)"
check "4 dry-run no ejecuta gsettings" "no" "$([ -e "$t/gsettings.log" ] && echo yes || echo no)"
rm -rf "$t"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
