#!/bin/bash
# Night light: GNOME native (Wayland) or Redshift (X11)

STATE_FILE="/tmp/zenbook-nightlight.state"

# Detect the graphical user + session type (works when run as root via systemd)
# Ronda 12 (B1): la pantalla de login también es una sesión de asiento, y este
# servicio corre al arrancar: tomaba la primera (gdm-greeter, medido el 21-dic a
# los 10 s del arranque) y configuraba el saludo en vez del dueño. Solo valen
# sesiones Wayland/X11 de usuarios normales; con NL_WAIT>0 espera a que entren.
GRAPHICAL_USER=""
SESSION_TYPE="${XDG_SESSION_TYPE:-}"
NL_WAIT="${NL_WAIT:-0}"          # s de espera máxima a que exista sesión (0 = no esperar)

find_graphical_session() {
    local sid _uid user _seat _rest t
    while read -r sid _uid user _seat _rest; do
        t=$(loginctl show-session "$sid" -p Type --value 2>/dev/null)
        case "$t" in wayland|x11) ;; *) continue ;; esac
        [ -n "$user" ] && [ "$(id -u "$user" 2>/dev/null || echo 0)" -ge 1000 ] || continue
        GRAPHICAL_USER=$(loginctl show-session "$sid" -p Name --value 2>/dev/null)
        [ -n "$SESSION_TYPE" ] || SESSION_TYPE="$t"
        return 0
    done < <(loginctl list-sessions --no-legend 2>/dev/null)
    return 1
}

waited=0
until find_graphical_session; do
    [ "$waited" -lt "$NL_WAIT" ] || break
    sleep 3
    waited=$((waited + 3))
done

gnome_nightlight() {
    # GNOME native Night Light via gsettings (works on Wayland and X11).
    # Devuelve 0 solo si el cambio quedó aplicado (ronda 12: antes devolvía 1
    # al apagar aunque todo fuera bien, y los avisos no miraban el resultado).
    if [ -z "$GRAPHICAL_USER" ]; then
        echo "No graphical user found" >&2
        return 1
    fi
    # v2: con bus de sesión del usuario (antes escribía en un store fantasma
    # sin DBUS_SESSION_BUS_ADDRESS y nunca aplicaba)
    local uid rc
    uid=$(id -u "$GRAPHICAL_USER")
    sudo -u "$GRAPHICAL_USER" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${uid}/bus" \
        XDG_RUNTIME_DIR="/run/user/${uid}" \
        gsettings set org.gnome.settings-daemon.plugins.color night-light-enabled "$1" 2>/dev/null
    rc=$?
    if [ "$1" = "true" ] && [ "$rc" -eq 0 ]; then
        sudo -u "$GRAPHICAL_USER" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${uid}/bus" \
            XDG_RUNTIME_DIR="/run/user/${uid}" \
            gsettings set org.gnome.settings-daemon.plugins.color night-light-temperature "${NIGHTLIGHT_TEMP:-3700}" 2>/dev/null
    fi
    return "$rc"
}

gnome_status() {
    if [ -z "$GRAPHICAL_USER" ]; then
        echo "unknown"
        return
    fi
    local uid; uid=$(id -u "$GRAPHICAL_USER")
    sudo -u "$GRAPHICAL_USER" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${uid}/bus" \
        XDG_RUNTIME_DIR="/run/user/${uid}" \
        gsettings get org.gnome.settings-daemon.plugins.color night-light-enabled 2>/dev/null
}

# Sin sesión gráfica de usuario no hay nada que hacer (y no es un fallo):
# GNOME recuerda el ajuste de cada usuario.
if [ -z "$GRAPHICAL_USER" ]; then
    echo "Sin sesión gráfica de usuario todavía: nada que hacer"
    exit 0
fi

case "${1:-toggle}" in
    on|auto)
        if [ "$SESSION_TYPE" = "wayland" ]; then
            # Ronda 12: no anunciar "ON" si gsettings falló
            if gnome_nightlight true; then echo "Night light ON"; else
                echo "ERROR: no se pudo activar la luz nocturna (gsettings falló: ¿hay sesión?)" >&2; exit 1
            fi
        else
            # redshift no lo instala el proyecto (ronda 6): fallo visible en
            # vez de command-not-found silencioso
            if ! command -v redshift >/dev/null 2>&1; then
                echo "Modo X11 requiere redshift (sudo apt install redshift)"; exit 1
            fi
            if ! pgrep -x redshift >/dev/null; then
                redshift -m randr -O 3500 &
                echo "Night light ON (3500K)"
            fi
        fi
        ;;
    off)
        if [ "$SESSION_TYPE" = "wayland" ]; then
            if gnome_nightlight false; then echo "Night light OFF"; else
                echo "ERROR: no se pudo apagar la luz nocturna (gsettings falló: ¿hay sesión?)" >&2; exit 1
            fi
        else
            redshift -x 2>/dev/null
            pkill -x redshift 2>/dev/null
            echo "Night light OFF"
        fi
        ;;
    toggle)
        if [ "$SESSION_TYPE" = "wayland" ]; then
            STATUS=$(gnome_status)
            if [ "$STATUS" = "true" ]; then
                if gnome_nightlight false; then echo "Night light OFF"; else
                    echo "ERROR: no se pudo apagar la luz nocturna (gsettings falló)" >&2; exit 1
                fi
            else
                if gnome_nightlight true; then echo "Night light ON"; else
                    echo "ERROR: no se pudo activar la luz nocturna (gsettings falló)" >&2; exit 1
                fi
            fi
        else
            if pgrep -x redshift >/dev/null; then
                redshift -x 2>/dev/null
                pkill -x redshift 2>/dev/null
                echo "Night light OFF"
            else
                redshift -m randr -O 3500 &
                echo "Night light ON (3500K)"
            fi
        fi
        ;;
    status)
        if [ "$SESSION_TYPE" = "wayland" ]; then
            echo "Night light: $(gnome_status)"
        else
            if pgrep -x redshift >/dev/null; then
                echo "Night light: ON (3500K)"
            else
                echo "Night light: OFF"
            fi
        fi
        ;;
    *)
        echo "Usage: $0 {on|off|toggle|status}"
        ;;
esac
