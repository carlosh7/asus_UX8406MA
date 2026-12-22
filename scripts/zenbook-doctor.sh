#!/bin/bash
# ============================================================================
# Zenbook Doctor — auto-validación, monitoreo y auto-reparación
#
# Corre como servicio oneshot periódico (zenbook-doctor.timer, 15 min).
# Verifica el estado del stack Zenbook Duo y aplica reparaciones conocidas
# y seguras, dejando todo registrado en /var/log/zenbook-doctor.log y
# notificando a la sesión gráfica cuando repara algo.
#
# Reparaciones que aplica:
#   1. Servicios habilitados caídos          -> restart
#   2. Servicios deshabilitados por accidente -> enable --now
#   3. Permisos de configs del sistema        -> chmod 644 (logrotate H1)
#   4. Límite de carga de batería             -> re-aplicar del conf
#   5. Mapeo táctil ausente en dconf          -> touch-remap.sh
#   6. Bindings de hotkeys ausentes           -> setup-hotkeys.sh
#   7. fnlock-mode corrupto/ausente           -> recrear
#   8. Doctor timer deshabilitado             -> re-habilitarse
#   9. Vigía de amps (zenbook-audio-guard)    -> reinicio si está caído; su
#      veredicto "ATASCADO" solo se registra (curarlo exige apagado completo)
#  10. Impulso del micrófono sin aplicar      -> mic-boost.sh (una vez por sesión)
#  11. Regla de sudo de brillo desactualizada -> zenbook-sudoers.sh (ronda 12, M11)
#
# Decisiones del dueño (ronda 12): /etc/zenbook-duo/doctor-ignore, una entrada
# por línea — un nombre de unidad que NO debe tocar (p. ej. zenbook-nightlight)
# o la palabra "user-settings" para que no re-aplique mapeo táctil ni atajos.
#
# Lo que NO hace: tocar hardware no verificado, reinstalar paquetes,
# ni "arreglar" cosas sin evidencia en el log.
# ============================================================================

set -u

# Las rutas aceptan override por entorno solo para el banco de pruebas
# (test-zenbook-doctor.sh); en producción valen las de la derecha.
CONF_DIR="${ZB_CONF_DIR:-/etc/zenbook-duo}"
LOG_FILE="${ZB_DOCTOR_LOG:-/var/log/zenbook-doctor.log}"
RUN_DIR="${ZB_RUN_DIR:-/run/zenbook-duo}"
POWER_DIR="${ZB_POWER_DIR:-/sys/class/power_supply}"
IIO_DIR="${ZB_IIO_DIR:-/sys/bus/iio/devices}"
BIN="${ZB_BIN:-/usr/local/bin}"
SYSUNIT_DIR="${ZB_SYSUNIT_DIR:-/etc/systemd/system}"
USER_RUN_DIR="${ZB_USER_RUN_DIR:-/run/user}"
IGNORE_FILE="$CONF_DIR/doctor-ignore"   # decisiones del dueño (ver cabecera)
REPAIRS=0
ERRORS=0

log_msg() { echo "[$(date '+%F %T')] $1" >> "$LOG_FILE" 2>/dev/null; }
repair()  { REPAIRS=$((REPAIRS + 1)); log_msg "REPARA: $1"; }
# Ronda 12: un error sin resolver cuenta en el resumen. Antes se escribía
# «ERROR: … no pudo reiniciarse» y dos líneas después «RESUMEN: todo OK».
doctor_error() { ERRORS=$((ERRORS + 1)); log_msg "ERROR: $*"; }
# ¿Está esta clave en doctor-ignore? (línea sola, con o sin comentario detrás)
ignored() { [ -f "$IGNORE_FILE" ] && grep -q -E "^[[:space:]]*$1[[:space:]]*(#.*)?$" "$IGNORE_FILE"; }

# --- Sesión gráfica (para dconf/gsettings/notify-send) ----------------------
gui_user() {
    # Ronda 12: la pantalla de login también es una sesión Wayland (medido:
    # a los 10 s del arranque la única sesión de asiento era gdm-greeter). Solo
    # cuentan las sesiones gráficas de usuarios normales (uid >= 1000).
    local sid t u
    while read -r sid _rest; do
        t=$(loginctl show-session "$sid" -p Type --value 2>/dev/null)
        if [ "$t" = "wayland" ] || [ "$t" = "x11" ]; then
            u=$(loginctl show-session "$sid" -p Name --value 2>/dev/null)
            [ -n "$u" ] || continue
            [ "$(id -u "$u" 2>/dev/null || echo 0)" -ge 1000 ] || continue
            echo "$u"
            return 0
        fi
    done < <(loginctl list-sessions --no-legend 2>/dev/null)
    return 1
}

run_as_gui() {  # run_as_gui <comando...> — ejecuta como usuario de sesión
    local u uid
    u=$(gui_user) || return 1
    uid=$(id -u "$u")
    sudo -u "$u" env DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
        XDG_RUNTIME_DIR="/run/user/$uid" "$@"
}

notify_gui() {
    run_as_gui notify-send -t 4000 -a 'Zenbook Doctor' "$1" 2>/dev/null || true
}

# --- 1. Servicios activos y habilitados -------------------------------------
# NOTA: zenbook-suspend-backlight queda FUERA — es oneshot de resume
# (WantedBy=suspend.target): "inactive" entre reanudaciones es su estado
# normal y el doctor lo "reparaba" en cada pasada (falso positivo, ronda 7).
# NOTA (ronda 11): zenbook-resume-audio también queda FUERA (retirado; lo
# sustituye zenbook-audio-guard, que sí es un servicio permanente).
MANAGED_UNITS="zenbook-duo brightness-sync zenbook-light-monitor zenbook-thermal \
zenbook-adaptive-brightness zenbook-config battery-limit zenbook-nightlight \
mic-boost zenbook-bt-keyboard zenbook-audio-guard"

for u in $MANAGED_UNITS; do
    ignored "$u" && continue      # el dueño lo dejó así a propósito
    en=$(systemctl is-enabled "$u.service" 2>/dev/null || true)
    st=$(systemctl is-active "$u.service" 2>/dev/null || true)
    if [ "$en" != "enabled" ]; then
        systemctl enable --now "$u.service" 2>/dev/null && repair "$u deshabilitado -> enable --now"
        continue
    fi
    if [ "$st" = "failed" ] || [ "$st" = "inactive" ]; then
        if systemctl restart "$u.service" 2>/dev/null; then
            repair "$u estaba $st -> reiniciado"
        else
            doctor_error "$u no pudo reiniciarse (revisar journal)"
        fi
    fi
done

# El propio timer del doctor
if [ "$(systemctl is-enabled zenbook-doctor.timer 2>/dev/null)" != "enabled" ]; then
    systemctl enable --now zenbook-doctor.timer 2>/dev/null && repair "doctor timer re-habilitado"
fi

# --- 2. Permisos de configs del sistema (logrotate rechaza 0664 — H1) -------
SYSTEM_CONFIGS="/etc/logrotate.d/zenbook-duo.conf /etc/modprobe.d/xe-gpu-optimize.conf \
/etc/sysctl.d/99-performance.conf /etc/tlp.d/01-zenbook.conf \
$SYSUNIT_DIR/zenbook-*.service $SYSUNIT_DIR/brightness-sync.service \
$SYSUNIT_DIR/battery-limit.service $SYSUNIT_DIR/mic-boost.service"
if [ "$(id -u)" -eq 0 ]; then      # sin root no se puede (ni se debe) tocar permisos
    for f in $SYSTEM_CONFIGS; do
        [ -f "$f" ] || continue
        perms=$(stat -c %a "$f" 2>/dev/null) || continue
        if [ "$perms" != "644" ]; then
            chmod 644 "$f" && repair "chmod 644 $f (era $perms)"
        fi
    done
fi

# --- 3. Límite de carga de batería ------------------------------------------
limit=$(awk -F= '$1=="battery_limit"{print $2}' "$CONF_DIR/zenbook-duo.conf" 2>/dev/null)
limit=${limit:-80}
case "$limit" in ''|*[!0-9]*) limit=80 ;; esac
[ "$limit" -gt 100 ] && limit=100
[ "$limit" -lt 20 ] && limit=20
for b in "$POWER_DIR"/BAT*/charge_control_end_threshold; do
    [ -f "$b" ] || continue
    cur=$(cat "$b" 2>/dev/null)
    if [ "$cur" != "$limit" ]; then
        echo "$limit" > "$b" 2>/dev/null && repair "batería $b: $cur -> $limit"
    fi
done

# --- 4/5. Mapeo táctil y hotkeys del usuario gráfico -------------------------
# Con "user-settings" en doctor-ignore el dueño dice que sus atajos y su mapeo
# táctil son suyos: no se re-aplican cada 15 minutos por encima de su elección.
if ! ignored user-settings && u=$(gui_user); then
    uid=$(id -u "$u")
    touch_missing=0
    for vp in 04f3:425a 04f3:425b; do
        val=$(sudo -u "$u" env DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
              XDG_RUNTIME_DIR="/run/user/$uid" \
              dconf read "/org/gnome/desktop/peripherals/touchscreens/$vp/output" 2>/dev/null)
        [ -n "$val" ] || touch_missing=1
    done
    if [ "$touch_missing" -eq 1 ]; then
        if "$BIN/touch-remap.sh" >/dev/null 2>&1; then
            repair "mapeo táctil ausente en dconf -> touch-remap re-aplicado"
        else
            doctor_error "touch-remap.sh falló re-aplicando el mapeo"
        fi
    fi

    kb=$(sudo -u "$u" env DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
         XDG_RUNTIME_DIR="/run/user/$uid" \
         gsettings get org.gnome.settings-daemon.plugins.media-keys custom-keybindings 2>/dev/null)
    case "$kb" in
        *custom0*) : ;;
        *)
            if sudo -u "$u" env DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
                XDG_RUNTIME_DIR="/run/user/$uid" "$BIN/setup-hotkeys.sh" >/dev/null 2>&1; then
                repair "bindings de hotkeys ausentes -> setup-hotkeys re-aplicado"
            else
                doctor_error "setup-hotkeys.sh falló (¿sin bus de sesión?)"
            fi
            ;;
    esac
fi

# --- 6. ALS sensor -----------------------------------------------------------
ls "$IIO_DIR"/iio:device*/in_illuminance_raw >/dev/null 2>&1 || \
    log_msg "AVISO: sensor ALS no presente (adaptive-brightness y kb-backlight degradados)"

# --- 7. fnlock-mode ----------------------------------------------------------
if [ ! -s "$CONF_DIR/fnlock-mode" ]; then
    echo 0 > "$CONF_DIR/fnlock-mode" 2>/dev/null \
        && chmod 664 "$CONF_DIR/fnlock-mode" 2>/dev/null \
        && repair "fnlock-mode ausente/vacío -> recreado (multimedia)"
fi

# --- 8. Amplificadores CS35L41 (ronda 11): SOLO LECTURA ------------------------
# El vigía (zenbook-audio-guard) prueba de verdad reproduciendo un silencio y
# deja su veredicto en /run/zenbook-duo/amp-last. Aquí no se prueba ni se toca
# nada: un atasco que el vigía no pudo curar solo se limpia apagando del todo.
if [ -r "$RUN_DIR/amp-last" ]; then
    case "$(cat "$RUN_DIR/amp-last" 2>/dev/null)" in
        *ATASCADO*)
            doctor_error "amps CS35L41 ATASCADOS en este arranque — el vigía no pudo recuperarlos; hace falta apagado completo (no reiniciar). Ver: journalctl -t amp-guard -b" ;;
        *OK*) : ;;   # sano: nada que decir
    esac
fi

# --- 10. Impulso del micrófono (ronda 12, A3) ----------------------------------
# mic-boost.service corre al arrancar, 3 s después de la pantalla de login: si
# la sesión todavía no existía, el impulso se quedó sin aplicar (era lo normal
# en cada arranque). Aquí se aplica una sola vez por sesión, cuando ya existe.
if u=$(gui_user); then
    uid=$(id -u "$u")
    if [ -x "$BIN/mic-boost.sh" ] && [ -S "$USER_RUN_DIR/$uid/bus" ] \
       && [ ! -e "$USER_RUN_DIR/$uid/zenbook-mic-boost.applied" ]; then
        if sudo -u "$u" env XDG_RUNTIME_DIR="$USER_RUN_DIR/$uid" MIC_WAIT=3 \
             "$BIN/mic-boost.sh" >/dev/null 2>&1; then
            repair "impulso del micrófono aplicado (al arrancar no había sesión)"
        fi
    fi
fi

# --- 11. Regla de sudo de brillo (ronda 12, M11) --------------------------------
# Las rutas exactas de /sys/class/backlight cambian si el kernel renumera la
# tarjeta; la regla se regenera con la misma pieza que la instaló.
if [ -x "$BIN/zenbook-sudoers.sh" ] && ! "$BIN/zenbook-sudoers.sh" --check >/dev/null 2>&1; then
    if "$BIN/zenbook-sudoers.sh" >/dev/null 2>&1; then
        repair "sudoers de brillo desactualizado -> regenerado (rutas de hoy)"
    else
        doctor_error "la regla de sudo de brillo no es válida y no se pudo regenerar (se conserva la anterior)"
    fi
fi

# --- Resumen -----------------------------------------------------------------
# El resumen dice la verdad: un error sin resolver pesa más que las reparaciones
if [ "$ERRORS" -gt 0 ]; then
    log_msg "RESUMEN: $ERRORS error(es) sin resolver$( [ "$REPAIRS" -gt 0 ] && echo " · $REPAIRS reparación(es) aplicada(s)")"
    notify_gui "Zenbook Doctor: $ERRORS error(es) sin resolver — ver $LOG_FILE"
elif [ "$REPAIRS" -gt 0 ]; then
    log_msg "RESUMEN: $REPAIRS reparación(es) aplicada(s)"
    notify_gui "Zenbook Doctor: $REPAIRS reparación(es) aplicadas (ver journal)"
else
    log_msg "RESUMEN: todo OK"
fi
