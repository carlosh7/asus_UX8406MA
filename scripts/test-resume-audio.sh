#!/bin/bash
# ============================================================================
# test-resume-audio.sh — banco del hook zenbook-resume-audio
#
# Simula (por PATH y rutas RA_*) el kernel log y el sysfs del driver
# cs35l41-hda. Escenarios:
#   S1: despertar sin fallos PUP          → no-op, sin escrituras
#   S2: fallos → reparado al 1er intento  → unbind+bind de los 2 amps
#   S3: fallos → 1er intento insuficiente → reintento → REPARADO (2º)
#   S4: fallos persistentes               → FALLO + aviso al usuario
# Uso: ./test-resume-audio.sh   (sin root)
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS+1)); echo "PASS: $1"
    else
        FAIL=$((FAIL+1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}

run_scenario() { # $1=nombre  $2..=contenido de cada llamada a journalctl (una línea por PUP o vacío)
    local name="$1"; shift
    local tmp scen bin i
    tmp="$(mktemp -d)"
    bin="$tmp/bin"
    scen="$tmp/scen"; mkdir -p "$scen" "$tmp/sysfs/bus/spi/drivers/cs35l41-hda" "$bin"
    echo 0 > "$scen/count"
    i=1
    for out in "$@"; do
        if [ -n "$out" ]; then
            printf '%s\n' "$out" > "$scen/$i.txt"
        else
            : > "$scen/$i.txt"
        fi
        i=$((i+1))
    done
    cat > "$bin/journalctl" <<EOF
#!/bin/bash
n=\$(cat "$scen/count" 2>/dev/null || echo 0); n=\$((n+1)); echo \$n > "$scen/count"
cat "$scen/\$n.txt" 2>/dev/null
EOF
    cat > "$bin/logger" <<EOF
#!/bin/sh
echo "\$*" >> "$tmp/logger.log"
EOF
    printf '#!/bin/sh\nexit 0\n' > "$bin/sudo"
    printf '#!/bin/sh\nexit 0\n' > "$bin/notify-send"
    chmod +x "$bin/"*
    RA_WINDOW=90 RA_SETTLE=0 RA_PROBE_WAIT=0 RA_REBIND_WAIT=0 \
    RA_SYSFS="$tmp/sysfs/bus/spi/drivers" \
    PATH="$tmp/bin:$PATH" \
    bash resume-audio-repair.sh > "$tmp/out.log" 2>&1
    echo "$tmp"
}

PUP='cs35l41-hda spi0-CSC3551:00-cs35l41-hda.0: Failed waiting for CS35L41_PUP_DONE_MASK: -110'

# --- S1: despertar limpio → no-op -------------------------------------------
t=$(run_scenario "S1" "" "")
check "S1 sin fallos: mensaje OK" "yes" "$(grep -q "OK: sin fallos" "$t/logger.log" && echo yes || echo no)"
check "S1 sin fallos: no escribe sysfs" "0" "$(cat "$t/sysfs/bus/spi/drivers/cs35l41-hda/unbind" 2>/dev/null | wc -l)"
rm -rf "$t"

# --- S2: fallo → reparado al 1er intento -------------------------------------
t=$(run_scenario "S2" "$PUP" "$PUP")
check "S2 detecta fallo" "yes" "$(grep -q "re-inicializando" "$t/logger.log" && echo yes || echo no)"
check "S2 unbind: 2 dispositivos" "2" "$(wc -l < "$t/sysfs/bus/spi/drivers/cs35l41-hda/unbind")"
check "S2 bind: 2 dispositivos" "2" "$(wc -l < "$t/sysfs/bus/spi/drivers/cs35l41-hda/bind")"
check "S2 resultado REPARADO" "yes" "$(grep -q "REPARADO" "$t/logger.log" && echo yes || echo no)"
rm -rf "$t"

# --- S3: 1er intento insuficiente → reintento --------------------------------
t=$(run_scenario "S3" "$PUP" "$PUP
$PUP" "$PUP")
check "S3 reintenta" "yes" "$(grep -q "2º intento" "$t/logger.log" && echo yes || echo no)"
check "S3 unbind: 4 escrituras (2 amps × 2 intentos)" "4" "$(wc -l < "$t/sysfs/bus/spi/drivers/cs35l41-hda/unbind")"
rm -rf "$t"

# --- S4: fallos persistentes → FALLO ------------------------------------------
t=$(run_scenario "S4" "$PUP" "$PUP
$PUP" "$PUP
$PUP")
check "S4 resultado FALLO" "yes" "$(grep -q "FALLO: amps siguen" "$t/logger.log" && echo yes || echo no)"
rm -rf "$t"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
