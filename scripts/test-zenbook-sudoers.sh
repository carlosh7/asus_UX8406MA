#!/bin/bash
# ============================================================================
# test-zenbook-sudoers.sh — banco de zenbook-sudoers.sh (ronda 12, M11)
#
# La regla de sudo del brillo debe seguir las rutas que expone el kernel HOY.
# Aquí todo es simulado: carpeta de retroiluminaciones y regla en un temporal,
# visudo simulado. Nunca se toca /etc/sudoers.d.
# Uso: ./test-zenbook-sudoers.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

SCRIPT="$(pwd)/zenbook-sudoers.sh"
PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/bl"
ME=$(id -un)
# visudo simulado: rechaza si el archivo contiene INVALID o si se le fuerza
cat > "$T/bin/visudo" <<EOF
#!/bin/sh
if [ "\${ZB_TEST_VISUDO_FAIL:-}" = 1 ]; then echo "stub: forced failure"; exit 1; fi
grep -q INVALID "\$2" && { echo "stub: invalid"; exit 1; }
exit 0
EOF
chmod +x "$T/bin/visudo"

bl() { mkdir -p "$T/bl/$1"; : > "$T/bl/$1/brightness"; }        # bl <nombre> → retroiluminación válida
run() { env ZB_SUDOERS="$T/sudoers" ZB_BACKLIGHT_DIR="$T/bl" ZB_VISUDO="$T/bin/visudo" PATH="$T/bin:/usr/bin:/bin" "$@"; }
active() { command grep -v -E '^\s*(#|$)' "$T/sudoers" 2>/dev/null; }

# --- 1: primera generación -----------------------------------------------------
bl intel_backlight; bl card1-eDP-2-backlight; mkdir -p "$T/bl/sin_brightness"   # esta no debe entrar
run "$SCRIPT" "$ME" > "$T/out" 2>&1; rc=$?
check "1 genera la regla (rc 0)" "0" "$rc"
check "1 incluye las dos rutas de brillo" "2" "$(active | command grep -o 'tee /sys/class/backlight/' | wc -l)"
check "1 incluye intel_backlight" "yes" "$(command grep -q 'tee /sys/class/backlight/intel_backlight/brightness' "$T/sudoers" && echo yes || echo no)"
check "1 incluye la de eDP-2" "yes" "$(command grep -q 'tee /sys/class/backlight/card1-eDP-2-backlight/brightness' "$T/sudoers" && echo yes || echo no)"
check "1 descarta la carpeta sin brightness" "no" "$(command grep -q sin_brightness "$T/sudoers" && echo yes || echo no)"
check "1 sin comodines en argumentos" "no" "$(active | command grep -q 'backlight/\*' && echo yes || echo no)"
check "1 conserva batería y rfkill" "4" "$(active | command grep -c -E 'charge_control_end_threshold|rfkill (block|unblock) bluetooth')"
check "1 cinco líneas de regla" "5" "$(active | wc -l)"

# --- 2: --check dice que está al día; un comentario distinto no cuenta ------------
run "$SCRIPT" --check > "$T/out" 2>&1; check "2 --check al día (rc 0)" "0" "$?"
sed -i '1s/.*/# encabezado cambiado a mano/' "$T/sudoers"
run "$SCRIPT" --check > "$T/out" 2>&1; check "2 los comentarios no cuentan" "0" "$?"

# --- 3: el kernel renumera → --check lo detecta y la regla se actualiza -------------
bl card0-eDP-2-backlight
run "$SCRIPT" --check > "$T/out" 2>&1; check "3 --check detecta el cambio (rc 1)" "1" "$?"
check "3 --check explica el motivo" "yes" "$(command grep -q DESACTUALIZADO "$T/out" && echo yes || echo no)"
run "$SCRIPT" > "$T/out" 2>&1; check "3 regenerada sin indicar usuario (rc 0)" "0" "$?"
check "3 conserva el usuario de la regla" "yes" "$(command grep -q "^$ME ALL=(root)" "$T/sudoers" && echo yes || echo no)"
check "3 incluye la ruta nueva" "yes" "$(command grep -q 'card0-eDP-2-backlight/brightness' "$T/sudoers" && echo yes || echo no)"
run "$SCRIPT" --check > /dev/null 2>&1; check "3 vuelve a estar al día" "0" "$?"

# --- 4: sudoers inválido → no se toca el archivo existente ---------------------------
bl card9-cambio          # hace falta un cambio para que intente regenerar
cp "$T/sudoers" "$T/antes"
ZB_TEST_VISUDO_FAIL=1 run "$SCRIPT" "$ME" > "$T/out" 2>&1; rc=$?
check "4 regla inválida: rc 1" "1" "$rc"
check "4 regla inválida: el archivo queda intacto" "yes" "$(cmp -s "$T/antes" "$T/sudoers" && echo yes || echo no)"
check "4 regla inválida: lo explica" "yes" "$(command grep -q 'NO se toca' "$T/out" && echo yes || echo no)"

# --- 5: usuario inexistente → error y no crea nada -------------------------------------
rm -f "$T/sudoers"
run "$SCRIPT" "no-existe-xyz" > "$T/out" 2>&1; rc=$?
check "5 usuario inexistente: rc 1" "1" "$rc"
check "5 usuario inexistente: no crea el archivo" "no" "$([ -e "$T/sudoers" ] && echo yes || echo no)"

# --- 6: sin ninguna retroiluminación → regla válida sin la línea de brillo -------------
rm -rf "$T/bl"; mkdir -p "$T/bl"
run "$SCRIPT" "$ME" > "$T/out" 2>&1; rc=$?
check "6 sin retroiluminaciones: rc 0" "0" "$rc"
check "6 sin retroiluminaciones: sin rutas de brillo" "0" "$(active | command grep -o 'tee /sys/class/backlight/' | wc -l)"
check "6 sin retroiluminaciones: 4 líneas" "4" "$(active | wc -l)"

# --- 7: argumentos ------------------------------------------------------------------
run "$SCRIPT" --chek > "$T/out" 2>&1; check "7 opción desconocida: rc 2" "2" "$?"
run "$SCRIPT" "$ME" extra > "$T/out" 2>&1; check "7 demasiados argumentos: rc 2" "2" "$?"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
