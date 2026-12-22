#!/bin/bash
# ============================================================================
# zenbook-sudoers.sh — regla de sudo limitada del proyecto, siempre al día
#
# Ronda 12 (M11): la regla permite `sudo tee` SIN contraseña solo sobre rutas
# EXACTAS de brillo (/sys/class/backlight/<nombre>/brightness). Si el kernel
# renumera o renombra la tarjeta tras una actualización, el nombre grabado el
# día de la instalación deja de existir y el brillo de la pantalla inferior se
# queda sin control, sin error visible. Por eso la misma pieza que la crea
# (install.sh) es la que el doctor pasa cada 15 minutos:
#
#   zenbook-sudoers.sh <usuario>   crea o actualiza la regla (solo si cambió)
#   zenbook-sudoers.sh --check     rc 0 = al día; rc 1 = falta o cambió
#
# Sin comodines en los argumentos A PROPÓSITO: un comodín tipo
# `/sys/class/backlight/*/brightness` también casa con rutas que escapan del
# directorio (p. ej. `…/backlight/../../../home/x/enlace/brightness`) y
# convertiría la regla en escritura arbitraria como root.
#
# Nunca se instala una regla que no pase `visudo -cf`: un sudoers roto rompe
# sudo para todo el sistema.
# ============================================================================
set -euo pipefail

SUDOERS="${ZB_SUDOERS:-/etc/sudoers.d/zenbook-duo}"
BACKLIGHT_DIR="${ZB_BACKLIGHT_DIR:-/sys/class/backlight}"
VISUDO="${ZB_VISUDO:-visudo}"

CHECK=0
USER_NAME=""
case "${1:-}" in
    --check) CHECK=1 ;;
    -h|--help)
        echo "uso: $0 [<usuario> | --check]"; echo "  sin argumentos: actualiza la regla para el usuario que ya figura en ella"; exit 0 ;;
    "") ;;      # sin argumentos: el usuario sale de la regla instalada (así lo llama el doctor)
    -*) echo "uso: $0 [<usuario> | --check]" >&2; exit 2 ;;
    *) USER_NAME="$1"; [ "${2:-}" = "" ] || { echo "uso: $0 <usuario> | --check" >&2; exit 2; } ;;
esac

# Usuario de la regla: argumento → regla ya instalada → SUDO_USER
if [ -z "$USER_NAME" ] && [ -f "$SUDOERS" ]; then
    USER_NAME=$(sed -n 's/^\([A-Za-z_][A-Za-z0-9_.-]*\) ALL=(root) NOPASSWD: .*/\1/p' "$SUDOERS" | head -1)
fi
if [ -z "$USER_NAME" ]; then USER_NAME="${SUDO_USER:-}"; fi
if [ -z "$USER_NAME" ]; then
    echo "ERROR: falta el usuario de la regla" >&2; exit 1
fi
if ! id -u "$USER_NAME" >/dev/null 2>&1; then
    echo "ERROR: no existe el usuario '$USER_NAME'" >&2; exit 1
fi

# Líneas activas (sin comentarios ni vacías): es lo que se compara
active_lines() { grep -v -E '^\s*(#|$)' || true; }

build_rule() {      # imprime la regla que corresponde HOY
    local paths="" bl name
    for bl in "$BACKLIGHT_DIR"/*; do
        [ -e "$bl/brightness" ] || continue
        name=$(basename "$bl")
        [ -n "$paths" ] && paths="$paths, "
        paths="$paths/usr/bin/tee /sys/class/backlight/${name}/brightness"
    done
    cat <<EOF
# Zenbook Duo - Limited sudo access for hardware control
# Generada por zenbook-sudoers.sh (no editar a mano: el doctor la rehace).
# NOTA: sin wildcards en argumentos (evtest/bk/fn-lock eliminados:
# el usuario pertenece al grupo input y los servicios corren como root).
$USER_NAME ALL=(root) NOPASSWD: /usr/bin/tee /sys/class/power_supply/BAT0/charge_control_end_threshold
$USER_NAME ALL=(root) NOPASSWD: /usr/bin/tee /sys/class/power_supply/BAT1/charge_control_end_threshold
EOF
    [ -n "$paths" ] && echo "$USER_NAME ALL=(root) NOPASSWD: $paths"
    cat <<EOF
$USER_NAME ALL=(root) NOPASSWD: /usr/sbin/rfkill block bluetooth
$USER_NAME ALL=(root) NOPASSWD: /usr/sbin/rfkill unblock bluetooth
EOF
}

desired=$(build_rule)
desired_active=$(printf '%s\n' "$desired" | active_lines)
installed_active=""
[ -f "$SUDOERS" ] && installed_active=$(active_lines < "$SUDOERS")

if [ -f "$SUDOERS" ] && [ "$desired_active" = "$installed_active" ]; then
    [ "$CHECK" -eq 1 ] && echo "sudoers al día ($SUDOERS, usuario $USER_NAME)"
    exit 0
fi
if [ "$CHECK" -eq 1 ]; then
    if [ -f "$SUDOERS" ]; then echo "sudoers DESACTUALIZADO ($SUDOERS): las rutas de brillo cambiaron"; else echo "sudoers AUSENTE ($SUDOERS)"; fi
    exit 1
fi

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
printf '%s\n' "$desired" > "$tmp"
chmod 0440 "$tmp"
if ! "$VISUDO" -cf "$tmp" >/dev/null 2>&1; then
    echo "ERROR: la regla generada no pasa visudo; NO se toca $SUDOERS" >&2
    "$VISUDO" -cf "$tmp" 2>&1 | sed 's/^/  /' >&2 || true
    exit 1
fi
own=()
[ "$(id -u)" -eq 0 ] && own=(-o root -g root)
install -m 0440 "${own[@]}" "$tmp" "$SUDOERS"
echo "sudoers instalado ($SUDOERS) para $USER_NAME: $(printf '%s\n' "$desired_active" | grep -c 'backlight/') línea(s) de brillo"
