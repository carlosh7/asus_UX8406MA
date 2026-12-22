#!/bin/bash
# ============================================================================
# test-mic-boost.sh — banco de mic-boost.sh (ronda 12, A3)
#
# Bug: el servicio corre al arrancar, antes del login; con `sleep 3` fijo el
# impulso del micrófono no se aplicaba en ningún arranque normal.
#
# Stubs por PATH: pw-dump (JSON con estado), wpctl, pw-cli, logger, sleep. El
# runtime del usuario es un temporal. Nunca se toca PipeWire real.
# Uso: ./test-mic-boost.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

SCRIPT="$(pwd)/mic-boost.sh"
PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}

# scenario <bus:sí|no> <listo:ahora|tarde|nunca> <sello:sí|no> <refleja:sí|no> [VAR=valor…]
scenario() {
    local bus=$1 ready=$2 stamp=$3 reflects=$4
    shift 4
    local T; T="$(mktemp -d)"
    mkdir -p "$T/bin" "$T/run"
    [ "$bus" = sí ] && python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$T/run/bus"
    [ "$stamp" = sí ] && : > "$T/run/zenbook-mic-boost.applied"
    case "$ready" in ahora) : > "$T/ready" ;; tarde) : > "$T/ready"; echo 2 > "$T/espera" ;; esac
    # pw-dump: vacío hasta que PipeWire "está listo"; luego un sink, una fuente
    # de auriculares (que NO vale) y el micrófono digital. La forma es la REAL
    # del equipo (medida el 21-dic con pw-dump): el volumen va en
    # info.params.Props; info.props no trae channelVolumes. Con $T/legado se
    # simula la forma vieja (en info.props), que también se acepta.
    cat > "$T/bin/pw-dump" <<EOF
#!/bin/bash
echo "pw-dump" >> "$T/cmds"
if [ -f "$T/espera" ]; then
    n=\$(( \$(cat "$T/espera") - 1 )); echo "\$n" > "$T/espera"
    [ "\$n" -le 0 ] && rm -f "$T/espera"
fi
[ -f "$T/espera" ] && { echo "[]"; exit 1; }      # todavía no lista
[ -f "$T/ready" ] || { echo "[]"; exit 1; }
ch=null; [ -f "$T/channels" ] && ch="\$(cat "$T/channels")"
en_props=""; en_params=", \"params\": {\"Props\": [{\"volume\": 1.0, \"mute\": false, \"channelVolumes\": \$ch, \"channelMap\": [\"FL\", \"FR\"], \"softMute\": false, \"softVolumes\": [5.0, 5.0]}]}"
[ -f "$T/legado" -o -n "${ZB_TEST_LEGADO:-}" ] && { en_props=", \"channelVolumes\": \$ch"; en_params=""; }
cat <<JSON
[{"id":58,"type":"PipeWire:Interface:Node","info":{"props":{"media.class":"Audio/Sink","node.nick":"Speaker"}}},
 {"id":61,"type":"PipeWire:Interface:Node","info":{"props":{"media.class":"Audio/Source","node.nick":"Headset Headphone Microphone"}}},
 {"id":59,"type":"PipeWire:Interface:Node","info":{"props":{"media.class":"Audio/Source","node.nick":"Meteor Lake Digital Microphone"\$en_props}\$en_params}}]
JSON
EOF
    printf '#!/bin/bash\necho "wpctl $*" >> %s/cmds\n' "$T" > "$T/bin/wpctl"
    # pw-cli "aplica": según el escenario deja el nodo con el impulso (sí), con
    # el impulso a medias (medias) o vuelto a 1.0 por otro (pisa); con «no» el
    # nodo no expone nada.
    printf '#!/bin/bash\necho "pw-cli $*" >> %s/cmds\ncase "%s" in sí) echo "[10.0, 10.0]" > %s/channels ;; pisa) echo "[1.0, 1.0]" > %s/channels ;; medias) echo "[10.0, 1.0]" > %s/channels ;; esac\nexit 0\n' "$T" "$reflects" "$T" "$T" "$T" > "$T/bin/pw-cli"
    printf '#!/bin/sh\necho "$*" >> %s/log\n' "$T" > "$T/bin/logger"
    printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"
    chmod +x "$T/bin/"*
    env -u XDG_RUNTIME_DIR PATH="$T/bin:/usr/bin:/bin" XDG_RUNTIME_DIR="$T/run" "$@" \
        bash "$SCRIPT" > "$T/out.log" 2>&1
    echo "$?" > "$T/rc"
    echo "$T"
}
log() { cat "$1/log" 2>/dev/null; }
count() { if [ -e "$2" ]; then grep -c -- "$1" "$2"; else echo 0; fi; }   # archivo ausente = 0

# --- 1: al arrancar todavía no hay sesión (sin bus) → lo deja dicho y sale bien ---------
t=$(scenario no ahora no sí)
check "1 sin sesión: código 0" "0" "$(cat "$t/rc")"
check "1 sin sesión: explica que lo hará el doctor" "yes" "$(grep -q 'lo aplicará el doctor' "$t/out.log" && echo yes || echo no)"
check "1 sin sesión: no toca PipeWire" "0" "$(count '^pw-cli' "$t/cmds")"
rm -rf "$t"

# --- 2: PipeWire listo → aplica al micrófono digital (no al de auriculares) y sella ----------
t=$(scenario sí ahora no sí)
check "2 aplica: código 0" "0" "$(cat "$t/rc")"
check "2 aplica sobre el nodo 59" "yes" "$(grep -q '^pw-cli set-param 59 Props' "$t/cmds" && echo yes || echo no)"
check "2 wpctl sobre el nodo 59" "yes" "$(grep -q '^wpctl set-volume 59 1.0' "$t/cmds" && echo yes || echo no)"
check "2 no toca el de auriculares (61)" "no" "$(grep -q -E ' 61 ' "$t/cmds" && echo yes || echo no)"
check "2 deja sello de sesión" "yes" "$([ -e "$t/run/zenbook-mic-boost.applied" ] && echo yes || echo no)"
check "2 registra el resultado" "yes" "$(grep -q 'channelVolumes=\[10.0, 10.0\]' "$t/log" && echo yes || echo no)"
rm -rf "$t"

# --- 3: PipeWire tarda dos sondeos → espera y aplica ---------------------------------------
t=$(scenario sí tarde no sí)
check "3 PipeWire tardío: aplica" "yes" "$([ -e "$t/run/zenbook-mic-boost.applied" ] && echo yes || echo no)"
check "3 PipeWire tardío: sondeó varias veces" "yes" "$([ "$(grep -c '^pw-dump' "$t/cmds")" -ge 3 ] && echo yes || echo no)"
rm -rf "$t"

# --- 4: PipeWire nunca expone el micrófono → no aplica, no miente, código 0 ------------------
t=$(scenario sí nunca no sí MIC_WAIT=6)
check "4 sin micrófono: código 0" "0" "$(cat "$t/rc")"
check "4 sin micrófono: no aplica nada" "0" "$(count '^pw-cli' "$t/cmds")"
check "4 sin micrófono: lo dice" "yes" "$(grep -q 'impulso NO aplicado' "$t/log" && echo yes || echo no)"
check "4 sin micrófono: sin sello" "no" "$([ -e "$t/run/zenbook-mic-boost.applied" ] && echo yes || echo no)"
check "4 sin micrófono: respeta MIC_WAIT" "3" "$(grep -c '^pw-dump' "$t/cmds")"
rm -rf "$t"

# --- 5: ya aplicado en esta sesión → no vuelve a tocar el volumen ----------------------------
t=$(scenario sí ahora sí sí)
check "5 con sello: no toca nada" "0" "$(count . "$t/cmds")"
check "5 con sello: código 0" "0" "$(cat "$t/rc")"
rm -rf "$t"

# --- 6: se envió pero el nodo no expone el valor → error honesto, sin sello ----------------
t=$(scenario sí ahora no no)
check "6 sin valor en el nodo: código 1" "1" "$(cat "$t/rc")"
check "6 sin valor en el nodo: registra ERROR" "yes" "$(grep -q 'ERROR: .*el nodo no expone channelVolumes' "$t/log" && echo yes || echo no)"
check "6 sin valor en el nodo: sin sello" "no" "$([ -e "$t/run/zenbook-mic-boost.applied" ] && echo yes || echo no)"
rm -rf "$t"

# --- 7: se envió pero algo devuelve el volumen a 1.0 → no se da por bueno ---------------------
t=$(scenario sí ahora no pisa)
check "7 lo pisan: código 1" "1" "$(cat "$t/rc")"
check "7 lo pisan: dice el valor real" "yes" "$(grep -q 'quedó en channelVolumes=\[1.0, 1.0\] (algo lo pisa)' "$t/log" && echo yes || echo no)"
check "7 lo pisan: sin sello" "no" "$([ -e "$t/run/zenbook-mic-boost.applied" ] && echo yes || echo no)"
rm -rf "$t"

# --- 8: un solo canal con impulso y otro sin → tampoco vale -------------------------------------
t=$(scenario sí ahora no medias)
check "8 a medias: código 1" "1" "$(cat "$t/rc")"
check "8 a medias: sin sello" "no" "$([ -e "$t/run/zenbook-mic-boost.applied" ] && echo yes || echo no)"
rm -rf "$t"

# --- 9: la forma vieja (valor en info.props) también se acepta -------------------------------
t=$(scenario sí ahora no sí ZB_TEST_LEGADO=1)
check "9 forma vieja: aplica y sella" "0sí" "$(cat "$t/rc")$([ -e "$t/run/zenbook-mic-boost.applied" ] && echo sí || echo no)"
rm -rf "$t"

# --- 10: regresión del 21-dic: forma real del equipo, impulso puesto → código 0 ----------------
# (pw-dump real: info.props sin channelVolumes, info.params.Props con [10.0, 10.0]).
# La primera versión de la comprobación decía «no se refleja» y el servicio fallaba.
t=$(scenario sí ahora no sí)
check "10 forma real del equipo: código 0" "0" "$(cat "$t/rc")"
check "10 forma real del equipo: sello" "yes" "$([ -e "$t/run/zenbook-mic-boost.applied" ] && echo yes || echo no)"
rm -rf "$t"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
