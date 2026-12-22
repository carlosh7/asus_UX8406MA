#!/bin/bash
# ============================================================================
# test-setup-touch-x11.sh — banco de setup-touch-x11.sh (sin X real)
#
# ronda 12 (M12): el mapeo táctil estaba INVERTIDO. Referencia verificada en
# hardware real: touch-remap.sh y config/99-touchscreen.conf —
#   04f3:425b = ELAN9008 = pantalla SUPERIOR -> eDP-1 (matriz mitad superior)
#   04f3:425a = ELAN9009 = pantalla INFERIOR -> eDP-2 (matriz mitad inferior)
#
# Stub de xinput por PATH: `list --id-only` devuelve IDs fijos (9008→12,
# 9009→15) y `set-prop` registra las llamadas. Se comprueba que cada panel
# recibe SU matriz.
# Uso: ./test-setup-touch-x11.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

SCRIPT="$(pwd)/setup-touch-x11.sh"
PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}

t="$(mktemp -d)"
mkdir -p "$t/bin"
cat > "$t/bin/xinput" <<EOF
#!/bin/bash
# list --id-only: ID fijo por panel; set-prop: registra la llamada
if [ "\$1" = list ] && [ "\$2" = --id-only ]; then
    case "\$*" in
        *"04F3:425B"*) echo 12 ;;   # ELAN9008 — superior
        *"04F3:425A"*) echo 15 ;;   # ELAN9009 — inferior
        *) exit 1 ;;
    esac
    exit 0
fi
if [ "\$1" = set-prop ]; then
    echo "\$*" >> "$t/setprop.log"
    exit 0
fi
exit 0
EOF
chmod +x "$t/bin/xinput"

env PATH="$t/bin:$PATH" bash "$SCRIPT" > "$t/out.log" 2>&1
RC=$?

check "exit 0 con los dos paneles detectados" "0" "$RC"
check "ELAN9008 (id 12) recibe la matriz de la MITAD SUPERIOR" "yes" \
    "$(grep -q '^set-prop 12 Coordinate Transformation Matrix 1.0 0.0 0.0 0.0 0.5 0.0 0.0 0.0 1.0$' "$t/setprop.log" && echo yes || echo no)"
check "ELAN9009 (id 15) recibe la matriz de la MITAD INFERIOR" "yes" \
    "$(grep -q '^set-prop 15 Coordinate Transformation Matrix 1.0 0.0 0.0 0.0 0.5 0.5 0.0 0.0 1.0$' "$t/setprop.log" && echo yes || echo no)"
check "no cruza las matrices (9009 sin matriz superior)" "no" \
    "$(grep -q '^set-prop 15 Coordinate Transformation Matrix 1.0 0.0 0.0 0.0 0.5 0.0 ' "$t/setprop.log" && echo yes || echo no)"
check "el eco dice Top touch ELAN9008" "yes" \
    "$(grep -q 'Top touch (ELAN9008' "$t/out.log" && echo yes || echo no)"
check "el eco dice Bottom touch ELAN9009" "yes" \
    "$(grep -q 'Bottom touch (ELAN9009' "$t/out.log" && echo yes || echo no)"

rm -rf "$t"
echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
