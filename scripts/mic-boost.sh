#!/bin/bash
# Microphone gain boost for the internal digital microphone
#
# %U en unidades de sistema expande a 0 (root): el runtime de PipeWire se deriva
# del UID efectivo del servicio (User=).
#
# Ronda 12 (A3): antes había aquí un `sleep 3` fijo y a aplicar. El servicio
# corre al arrancar, 3 s después de la pantalla de login —antes de que exista la
# sesión y su PipeWire—, así que en un arranque normal el impulso NO se aplicaba
# nunca (medido el 21-dic: corrió a las 15:31:52 y el nodo del micrófono quedó
# sin channelVolumes). Ahora:
#   - espera a que PipeWire exponga el micrófono (MIC_WAIT s, 90 por defecto);
#   - se aplica UNA vez por sesión (sello en el runtime del usuario, que
#     desaparece al cerrar sesión): re-aplicarlo cada 15 min pisaría el volumen
#     que el dueño elija;
#   - comprueba el resultado leyendo el nodo: no dice "aplicado" si no lo hizo.
# Sin sesión todavía sale con 0 dejándolo dicho: lo aplica el doctor al verla.
XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export XDG_RUNTIME_DIR
MIC_WAIT="${MIC_WAIT:-90}"                    # s esperando a PipeWire
MIC_CLASS_MATCH="${MIC_MATCH:-Digital}"       # node.nick de la fuente interna
STAMP="$XDG_RUNTIME_DIR/zenbook-mic-boost.applied"

say() { logger -t mic-boost -- "$*" 2>/dev/null || true; echo "$*" >&2; }

mic_prop() {  # mic_prop <id|propiedad> → valor de la fuente interna, o vacío
    pw-dump 2>/dev/null | python3 -c '
import json, sys
want, prop = sys.argv[1], sys.argv[2]
try:
    data = json.load(sys.stdin)
except ValueError:
    sys.exit(1)
def show(val):
    print(json.dumps(val) if isinstance(val, (list, dict)) else val)
for obj in data:
    info = obj.get("info", {})
    props = info.get("props", {})
    nick = props.get("node.nick", "")
    if not (props.get("media.class") == "Audio/Source" and want in nick
            and "Headphone" not in nick):
        continue
    if prop == "id":
        print(obj["id"])
        sys.exit(0)
    # El volumen de un nodo ALSA vive en sus PARÁMETROS (info.params.Props),
    # no en info.props: en el equipo real info.props.channelVolumes es siempre
    # None aunque el impulso esté aplicado (medido el 21-dic: la primera versión
    # de esta comprobación daba «no se refleja» con el impulso puesto).
    for par in info.get("params", {}).get("Props", []):
        if par.get(prop) is not None:
            show(par[prop])
            sys.exit(0)
    if props.get(prop) is not None:
        show(props.get(prop))
        sys.exit(0)
sys.exit(1)
' "$MIC_CLASS_MATCH" "$1"
}

boosted() {  # boosted <lista JSON> → 0 si TODOS los canales tienen el impulso (≥ 9.9)
    python3 -c '
import json, sys
try:
    v = json.loads(sys.argv[1])
    ok = isinstance(v, list) and len(v) > 0 and all(float(x) >= 9.9 for x in v)
except (ValueError, TypeError):
    ok = False
sys.exit(0 if ok else 1)
' "$1" 2>/dev/null
}

[ -e "$STAMP" ] && exit 0                    # ya aplicado en esta sesión

if [ ! -S "$XDG_RUNTIME_DIR/bus" ]; then
    say "sin sesión de usuario todavía: el impulso del micrófono lo aplicará el doctor al iniciar sesión"
    exit 0
fi

tries=$(( MIC_WAIT / 3 )); [ "$tries" -lt 1 ] && tries=1
i=0
MIC_ID=""
while :; do
    MIC_ID=$(mic_prop id) && [ -n "$MIC_ID" ] && break
    MIC_ID=""
    [ "$i" -ge "$tries" ] && break
    i=$((i + 1))
    sleep 3
done
if [ -z "$MIC_ID" ]; then
    say "PipeWire no expuso el micrófono en ${MIC_WAIT}s: impulso NO aplicado"
    exit 0            # no es un fallo del servicio (otro perfil, micrófono ausente)
fi

wpctl set-volume "$MIC_ID" 1.0 >/dev/null 2>&1
pw-cli set-param "$MIC_ID" Props "{ volume: 1.0, channelVolumes: [10.0, 10.0], softVolumes: [5.0, 5.0], mute: false, softMute: false }" >/dev/null 2>&1

# Comprobar leyendo el nodo (hasta 1,5 s). No basta con que haya un valor:
# tiene que ser el impulso (≥ 9.9 por canal); si algo lo pisa (p. ej. el
# gestor de sesión devuelve el volumen guardado) se dice, no se da por bueno.
i=0
got=""
while [ "$i" -lt 5 ]; do
    got=$(mic_prop channelVolumes)
    [ -n "$got" ] && boosted "$got" && break
    i=$((i + 1))
    sleep 0.3
done
if [ -z "$got" ]; then
    say "ERROR: se envió el impulso al nodo $MIC_ID pero el nodo no expone channelVolumes"
    exit 1
fi
if ! boosted "$got"; then
    say "ERROR: se envió el impulso al nodo $MIC_ID pero quedó en channelVolumes=$got (algo lo pisa)"
    exit 1
fi
touch "$STAMP" 2>/dev/null
say "impulso del micrófono aplicado (nodo $MIC_ID: channelVolumes=$got)"
