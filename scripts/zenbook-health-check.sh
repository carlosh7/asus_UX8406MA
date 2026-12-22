#!/bin/bash
# ============================================================================
# Zenbook Duo - Post-Install Health Check
# Verifies all components are working after installation
# Can be run as normal user or via sudo (auto-detects the graphical session)
#
# Es la última puerta de install.sh y deploy.sh. Ronda 12 (AUDIT §17.4, N15):
#   - cada «✅» prueba algo de verdad: el del micrófono salía verde con o sin
#     impulso (wpctl enseña «Volume: 1.00» en los dos casos);
#   - las rutas de sysfs se buscan (tarjeta DRM, zona térmica, perfil), no se
#     suponen: el kernel renumera;
#   - el teclado vale por USB o por Bluetooth (mismo criterio que la luz del
#     teclado), la pantalla de login no es «el dueño» (mismo caso que B1), el
#     límite de carga se lee de la config del dueño y el vigía de audio entra
#     en la lista de servicios.
# Banco: test-zenbook-health-check.sh (simula sysfs con ZB_SYSFS y los comandos
# por PATH). Este guion SOLO LEE: no toca hardware ni ajustes.
# ============================================================================

ERRORS=0
WARNINGS=0
REBOOT_PENDING=0

# Las rutas aceptan override por entorno solo para el banco de pruebas; en
# producción valen las de la derecha.
SYSFS="${ZB_SYSFS:-/sys}"
HID_DEVICES_DIR="${ZB_HID_DEVICES_DIR:-$SYSFS/bus/hid/devices}"
CONF_DIR="${ZB_CONF_DIR:-/etc/zenbook-duo}"
USER_RUN_DIR="${ZB_USER_RUN_DIR:-/run/user}"

# Detect graphical user/session (works when run as root)
# Ronda 12: manda la sesión gráfica de quien lo lanza —sudo deja al dueño en
# SUDO_USER; sin sudo es $USER—. Si no la tiene, la primera sesión gráfica de
# un usuario normal. La pantalla de login también es una sesión Wayland, pero
# de «gdm»: con ella gsettings y pw-dump miran al usuario equivocado (mismo
# caso que B1 de AUDIT §17).
session_type_of() {  # session_type_of <usuario> → wayland|x11 (su 1.ª sesión gráfica)
    local sid
    while read -r sid _rest; do
        if [ "$(loginctl show-session "$sid" -p Name --value 2>/dev/null)" = "$1" ]; then
            case "$(loginctl show-session "$sid" -p Type --value 2>/dev/null)" in
                wayland|x11) loginctl show-session "$sid" -p Type --value 2>/dev/null; return 0 ;;
            esac
        fi
    done < <(loginctl list-sessions --no-legend 2>/dev/null)
    return 1
}
detect_session() {
    local sid u t
    for u in "${SUDO_USER:-}" "${USER:-}"; do
        if [ -n "$u" ] && [ "$(id -u "$u" 2>/dev/null || echo 0)" -ge 1000 ] && t=$(session_type_of "$u"); then
            GRAPHICAL_USER="$u"; SESSION_TYPE="$t"; return 0
        fi
    done
    while read -r sid _rest; do
        u=$(loginctl show-session "$sid" -p Name --value 2>/dev/null)
        [ -n "$u" ] || continue
        [ "$(id -u "$u" 2>/dev/null || echo 0)" -ge 1000 ] || continue
        case "$(loginctl show-session "$sid" -p Type --value 2>/dev/null)" in
            wayland|x11) GRAPHICAL_USER="$u"; SESSION_TYPE=$(loginctl show-session "$sid" -p Type --value); return 0 ;;
        esac
    done < <(loginctl list-sessions --no-legend 2>/dev/null)
    GRAPHICAL_USER=""; SESSION_TYPE=""
}

# Teclado físico: por USB (lsusb) o por Bluetooth. El criterio de Bluetooth es
# el de kb-backlight-unified.sh y suspend-backlight.sh (ronda 12, B5): el
# identificador HID del teclado desprendido es 0005:00000B05:00001B2D.
keyboard_bt() {
    local uevent
    for uevent in "$HID_DEVICES_DIR"/*/uevent; do
        if [ -r "$uevent" ] && grep -q "^HID_ID=0005:00000B05:00001B2D" "$uevent" 2>/dev/null; then
            return 0
        fi
    done
    return 1
}

GRAPHICAL_USER=""
SESSION_TYPE="${XDG_SESSION_TYPE:-}"
detect_session
[ -n "$GRAPHICAL_USER" ] || GRAPHICAL_USER="$(logname 2>/dev/null || echo "")"
GRAPHICAL_UID=$(id -u "$GRAPHICAL_USER" 2>/dev/null || echo "1000")
# Session bus for the graphical user (needed for gsettings/gdbus)
if [ -n "$GRAPHICAL_UID" ] && [ -S "$USER_RUN_DIR/$GRAPHICAL_UID/bus" ]; then
    export DBUS_SESSION_BUS_ADDRESS="unix:path=$USER_RUN_DIR/$GRAPHICAL_UID/bus"
fi
# Helper: run as the graphical user (only via sudo if we are not that user/root)
# Ronda 12 (N19): sudo arranca el comando con un entorno LIMPIO, sin la dirección
# del bus de sesión. Sin ella gdbus no encuentra a Mutter y el revisador avisaba
# «Mutter display config not reachable» en cada despliegue, con el escritorio
# sano (medido el 21-dic: «Cannot autolaunch D-Bus without X11 $DISPLAY»). El
# contexto de sesión se pasa a mano: es lo único que el salto a usuario pierde.
as_user() {
    if [ "$(id -u)" -eq "$GRAPHICAL_UID" ]; then
        "$@"
    else
        sudo -u "$GRAPHICAL_USER" env \
            XDG_RUNTIME_DIR="$USER_RUN_DIR/$GRAPHICAL_UID" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=$USER_RUN_DIR/$GRAPHICAL_UID/bus" \
            "$@"
    fi
}

echo "╔══════════════════════════════════════════════════════╗"
echo "║       ZENBOOK DUO - POST-INSTALL HEALTH CHECK       ║"
echo "╚══════════════════════════════════════════════════════╝"
echo "  Usuario gráfico: ${GRAPHICAL_USER:-(no detectado)}  Sesión: ${SESSION_TYPE:-?}"
echo ""

# 1. Services
echo "📦 SERVICIOS"
echo "────────────"
# (ronda 6) auto-display se omite: deshabilitado por diseño (duplica al daemon C)
# zenbook-doctor es oneshot: se valida por su TIMER, no por el servicio
# (ronda 12) zenbook-audio-guard es el vigía permanente de los amplificadores
for svc in zenbook-duo zenbook-thermal zenbook-light-monitor zenbook-adaptive-brightness brightness-sync zenbook-config battery-limit zenbook-nightlight mic-boost zenbook-bt-keyboard zenbook-audio-guard; do
    status=$(systemctl is-active ${svc}.service 2>/dev/null)
    enabled=$(systemctl is-enabled ${svc}.service 2>/dev/null)
    if [ "$status" = "active" ] && [ "$enabled" = "enabled" ]; then
        echo "  ✅ $svc (active + enabled)"
    elif [ "$status" = "active" ]; then
        echo "  ⚠️  $svc active but not enabled"
        WARNINGS=$((WARNINGS + 1))
    else
        echo "  ❌ $svc ($status)"
        ERRORS=$((ERRORS + 1))
    fi
done

# Zenbook Doctor (oneshot): válido por su timer activo+habilitado
doc_t_status=$(systemctl is-active zenbook-doctor.timer 2>/dev/null)
doc_t_enabled=$(systemctl is-enabled zenbook-doctor.timer 2>/dev/null)
if [ "$doc_t_status" = "active" ] && [ "$doc_t_enabled" = "enabled" ]; then
    echo "  ✅ zenbook-doctor.timer (active + enabled)"
else
    echo "  ❌ zenbook-doctor.timer ($doc_t_status/$doc_t_enabled)"
    ERRORS=$((ERRORS + 1))
fi
echo ""

# 2. ALS Sensor
echo "📷 SENSOR ALS"
echo "─────────────"
ALS_PATH=$(ls "$SYSFS"/bus/iio/devices/iio:device*/in_illuminance_raw 2>/dev/null | head -n 1)
if [ -n "$ALS_PATH" ] && [ -f "$ALS_PATH" ]; then
    ALS_VAL=$(cat "$ALS_PATH" 2>/dev/null)
    echo "  ✅ ALS sensor: $ALS_VAL ($ALS_PATH)"
else
    echo "  ❌ ALS sensor not found"
    ERRORS=$((ERRORS + 1))
fi
echo ""

# 3. Keyboard
echo "⌨️  TECLADO"
echo "──────────"
if lsusb 2>/dev/null | grep -q "0b05:1b2c"; then
    echo "  ✅ USB keyboard attached"
elif keyboard_bt; then
    echo "  ✅ Bluetooth keyboard attached"
else
    echo "  ⚠️  Keyboard not attached (normal if detached)"
    WARNINGS=$((WARNINGS + 1))
fi
echo ""

# 4. Display
echo "🖥️  DISPLAY"
echo "──────────"
# Ronda 12: la pantalla se busca donde esté (card0, card1…). Antes se probaba
# «card*/eDP-1» (una ruta que no existe: los conectores son hermanos de la
# tarjeta) y solo funcionaba por el valor por defecto «card1».
EDP1=$(ls "$SYSFS"/class/drm/card*-eDP-1/status 2>/dev/null | head -n 1)
if [ -n "$EDP1" ]; then
    echo "  ✅ eDP-1: $(cat "$EDP1")"
else
    echo "  ❌ eDP-1 not found"
    ERRORS=$((ERRORS + 1))
fi
EDP2=$(ls "$SYSFS"/class/drm/card*-eDP-2/status 2>/dev/null | head -n 1)
if [ -n "$EDP2" ]; then
    echo "  ✅ eDP-2: $(cat "$EDP2")"
else
    echo "  ⚠️  eDP-2 not found"
    WARNINGS=$((WARNINGS + 1))
fi
echo ""

# 5. USB Power Management (autosuspend)
echo "🔌 USB POWER MANAGEMENT"
echo "──────────────────────"
for dev in "$SYSFS"/bus/usb/devices/*/idVendor; do
    vid=$(cat "$dev" 2>/dev/null)
    pid=$(cat "${dev%/idVendor}/idProduct" 2>/dev/null)
    case "$vid:$pid" in
        8087:0033|0b05:1b2c)
            auto=$(cat "${dev%/idVendor}/power/autosuspend" 2>/dev/null)
            if [ "$auto" = "-1" ]; then
                echo "  ✅ $vid:$pid autosuspend=$auto (disabled, correct)"
            else
                echo "  ❌ $vid:$pid autosuspend=$auto (expected -1)"
                ERRORS=$((ERRORS + 1))
            fi
            ;;
    esac
done
echo ""

# 6. Fan
echo "🌀 FAN"
echo "──────"
FAN_PATH=""
for hwmon in "$SYSFS"/class/hwmon/hwmon*/name; do
    if [ "$(cat "$hwmon" 2>/dev/null)" = "asus" ]; then
        dir=$(dirname "$hwmon")
        if [ -f "$dir/fan1_input" ]; then
            FAN_PATH="$dir/fan1_input"
            break
        fi
    fi
done
if [ -n "$FAN_PATH" ]; then
    FAN_RPM=$(cat "$FAN_PATH" 2>/dev/null)
    echo "  ✅ Fan: ${FAN_RPM} RPM ($FAN_PATH)"
else
    echo "  ⚠️  Fan sensor not found (may need reboot)"
    WARNINGS=$((WARNINGS + 1))
fi
echo ""

# 7. Battery
echo "🔋 BATERÍA"
echo "──────────"
BAT_LIMIT=$(cat "$SYSFS"/class/power_supply/BAT0/charge_control_end_threshold 2>/dev/null)
BAT_LEVEL=$(cat "$SYSFS"/class/power_supply/BAT0/capacity 2>/dev/null)
# El límite esperado es el que el dueño puso en su config (como el doctor y
# battery-limit), no un 80 fijo: quien elige 60 no debe ver un aviso falso.
WANT_LIMIT=$(awk -F= '$1=="battery_limit"{print $2}' "$CONF_DIR/zenbook-duo.conf" 2>/dev/null)
case "$WANT_LIMIT" in ''|*[!0-9]*) WANT_LIMIT=80 ;; esac
if [ -n "$BAT_LIMIT" ]; then
    if [ "$BAT_LIMIT" = "$WANT_LIMIT" ]; then
        echo "  ✅ Charge limit: ${BAT_LIMIT}%"
    else
        echo "  ⚠️  Charge limit: ${BAT_LIMIT}% (expected $WANT_LIMIT)"
        WARNINGS=$((WARNINGS + 1))
    fi
else
    echo "  ❌ Charge limit not set"
    ERRORS=$((ERRORS + 1))
fi
echo "  📊 Current level: ${BAT_LEVEL}%"
echo ""

# 8. Night Light (Wayland/GSettings)
echo "🌙 NIGHT LIGHT"
echo "──────────────"
if [ -n "$GRAPHICAL_USER" ]; then
    NL=$(as_user gsettings get org.gnome.settings-daemon.plugins.color night-light-enabled 2>/dev/null)
    if [ "$NL" = "true" ]; then
        echo "  ✅ Night light enabled"
    else
        echo "  ⚠️  Night light: $NL (expected true; uses redshift on X11)"
        WARNINGS=$((WARNINGS + 1))
    fi
else
    echo "  ⚠️  No graphical user detected, cannot check night light"
    WARNINGS=$((WARNINGS + 1))
fi
echo ""

# 9. Microphone boost (PipeWire)
echo "🎤 MIC BOOST"
echo "────────────"
# Ronda 12 (A3): el impulso son channelVolumes ≥ 10 por canal en el micrófono
# digital. wpctl enseña «Volume: 1.00» con o sin impulso, así que la línea de
# antes era verde en los dos casos. Ahora se lee el nodo, con la misma regla
# que mic-boost.sh para elegir el micrófono (fuente interna «Digital», no la
# de auriculares) y el valor en info.params.Props (donde está de verdad).
if [ -n "$GRAPHICAL_USER" ] && [ -S "$USER_RUN_DIR/$GRAPHICAL_UID/bus" ]; then
    MIC_VOLS=$(as_user env XDG_RUNTIME_DIR=$USER_RUN_DIR/$GRAPHICAL_UID pw-dump 2>/dev/null | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except ValueError:
    sys.exit(1)
for obj in data:
    info = obj.get("info", {})
    props = info.get("props", {})
    nick = props.get("node.nick", "")
    if not (props.get("media.class") == "Audio/Source" and "Digital" in nick
            and "Headphone" not in nick):
        continue
    for par in info.get("params", {}).get("Props", []):
        if par.get("channelVolumes") is not None:
            print(json.dumps(par["channelVolumes"])); sys.exit(0)
    if props.get("channelVolumes") is not None:
        print(json.dumps(props["channelVolumes"])); sys.exit(0)
sys.exit(1)
' 2>/dev/null)
    if [ -z "$MIC_VOLS" ]; then
        echo "  ⚠️  Cannot read mic boost (PipeWire not ready?)"
        WARNINGS=$((WARNINGS + 1))
    elif python3 -c '
import json, sys
try:
    v = json.loads(sys.argv[1])
    ok = isinstance(v, list) and len(v) > 0 and all(float(x) >= 9.9 for x in v)
except (ValueError, TypeError):
    ok = False
sys.exit(0 if ok else 1)
' "$MIC_VOLS" 2>/dev/null; then
        echo "  ✅ Mic boost applied (channelVolumes=$MIC_VOLS)"
    else
        echo "  ⚠️  Mic boost NOT applied this session (channelVolumes=$MIC_VOLS) — the doctor applies it on its next pass: sudo systemctl start zenbook-doctor.service"
        WARNINGS=$((WARNINGS + 1))
    fi
else
    echo "  ⚠️  No graphical session bus, cannot check mic boost"
    WARNINGS=$((WARNINGS + 1))
fi
echo ""

# 10. Touch Mapping (Wayland/Mutter)
echo "📱 TOUCH MAPPING"
echo "────────────────"
TOP_DEV=""
BOT_DEV=""
for d in "$SYSFS"/class/input/input*/name; do
    name=$(cat "$d" 2>/dev/null)
    case "$name" in
        # Cableado real verificado en hardware (B8, commit 8f237da):
        # 425b (ELAN9008) = panel SUPERIOR, 425a (ELAN9009) = panel inferior
        "ELAN9008:00 04F3:425B") TOP_DEV="$name";;
        "ELAN9009:00 04F3:425A") BOT_DEV="$name";;
    esac
done
if [ -n "$TOP_DEV" ] && [ -n "$BOT_DEV" ]; then
    echo "  ✅ Touch controllers detected"
    echo "     Top: $TOP_DEV"
    echo "     Bottom: $BOT_DEV"
else
    echo "  ⚠️  Touch controllers not found (top/bottom)"
    WARNINGS=$((WARNINGS + 1))
fi
if [ -n "$GRAPHICAL_USER" ]; then
    if as_user gdbus call --session --dest org.gnome.Mutter.DisplayConfig --object-path /org/gnome/Mutter/DisplayConfig --method org.gnome.Mutter.DisplayConfig.GetCurrentState >/dev/null 2>&1; then
        echo "  ✅ Mutter display config reachable (touch remap available)"
    else
        echo "  ⚠️  Mutter display config not reachable (touch remap via 'duo')"
        WARNINGS=$((WARNINGS + 1))
    fi
fi
echo ""

# 11. Audio (CS35L41 smart amps may need a FULL power-off to recover)
echo "🔊 AUDIO"
echo "────────"
AUDIO_MODULE_LOADED=0
[ -d "$SYSFS"/module/snd_hda_intel ] && AUDIO_MODULE_LOADED=1
[ -d "$SYSFS"/module/snd_sof_pci_intel_mtl ] && AUDIO_MODULE_LOADED=1
if [ "$AUDIO_MODULE_LOADED" -eq 1 ]; then
    PUP_ERRORS=$(journalctl -k -b --no-pager 2>/dev/null | grep -c "CS35L41_PUP_DONE_MASK: -110" || true)
    if [ -n "$PUP_ERRORS" ] && [ "$PUP_ERRORS" -gt 0 ]; then
        echo "  ❌ CS35L41 amps in broken state ($PUP_ERRORS PUP_DONE error(s))"
        echo "     Known shared-reset bug: a reboot does NOT recover it."
        echo "     Fix: sudo poweroff, wait ~30s, power on."
        ERRORS=$((ERRORS + 1))
    elif pgrep -x pipewire >/dev/null 2>&1; then
        echo "  ✅ PipeWire active, audio OK (0 PUP_DONE errors)"
    else
        echo "  ⚠️  Audio module loaded, amps OK, but PipeWire not running"
        WARNINGS=$((WARNINGS + 1))
    fi
else
    echo "  ⚠️  Audio module not loaded yet (requires reboot)"
    WARNINGS=$((WARNINGS + 1))
    REBOOT_PENDING=1
fi
echo ""

# 12. WiFi (module may need reboot)
echo "📶 WIFI"
echo "───────"
if [ -d "$SYSFS"/module/iwlwifi ]; then
    echo "  ✅ WiFi module loaded"
else
    echo "  ⚠️  WiFi module not loaded yet (requires reboot)"
    WARNINGS=$((WARNINGS + 1))
    REBOOT_PENDING=1
fi
echo ""

# 13. Thermal / CPU temp
echo "🌡️  THERMAL"
echo "──────────"
# Ronda 12: la zona del CPU se busca por nombre y con el mismo respaldo que
# thermal-monitor.sh (x86_pkg_temp y, si el kernel la renombra, TCPU); el
# perfil, en cualquier índice (antes solo platform-profile-0).
TEMP=""
for tz in "$SYSFS"/class/thermal/thermal_zone*/type; do
    case "$(cat "$tz" 2>/dev/null)" in
        x86_pkg_temp) TEMP=$(cat "${tz%/*}/temp" 2>/dev/null); break ;;
    esac
done
if [ -z "$TEMP" ]; then
    for tz in "$SYSFS"/class/thermal/thermal_zone*/type; do
        case "$(cat "$tz" 2>/dev/null)" in
            TCPU) TEMP=$(cat "${tz%/*}/temp" 2>/dev/null); break ;;
        esac
    done
fi
PROFILE=""
for p in "$SYSFS"/devices/platform/asus-nb-wmi/platform-profile/platform-profile-*/profile; do
    if [ -f "$p" ]; then PROFILE=$(cat "$p" 2>/dev/null); break; fi
done
if [ -n "$TEMP" ]; then
    echo "  ✅ CPU temp: $((TEMP/1000))°C"
else
    echo "  ❌ Cannot read CPU temp"
    ERRORS=$((ERRORS + 1))
fi
echo "  📊 Profile: $PROFILE"
echo ""

# 14. Updates
echo "🔒 ACTUALIZACIONES"
echo "──────────────────"
# Ronda 12: si apt no responde se dice (mismo caso que N10 en zenbook-boot-test):
# «todo al día» y «no pude mirar» no son lo mismo.
APT_OUT=$(apt list --upgradable 2>/dev/null); APT_RC=$?
if [ "$APT_RC" -ne 0 ]; then
    echo "  ⚠️  No se pudo consultar apt (código $APT_RC): actualizaciones pendientes desconocidas"
    WARNINGS=$((WARNINGS + 1))
else
    UPDATES=$(printf '%s\n' "$APT_OUT" | grep -c upgradable)
    if [ "$UPDATES" = "0" ]; then
        echo "  ✅ System up to date"
    else
        echo "  ⚠️  $UPDATES paquete(s) pendientes"
        WARNINGS=$((WARNINGS + 1))
    fi
fi
echo ""

# Summary
echo "════════════════════════════════════════════════════════"
if [ $REBOOT_PENDING -eq 1 ]; then
    echo "  ℹ️  Algunos módulos requieren REINICIO para cargarse"
fi
if [ $ERRORS -eq 0 ] && [ $WARNINGS -eq 0 ]; then
    echo "  ✅ ALL CHECKS PASSED"
elif [ $ERRORS -eq 0 ]; then
    echo "  ⚠️  PASSED with $WARNINGS warning(s)"
else
    echo "  ❌ FAILED: $ERRORS error(s), $WARNINGS warning(s)"
fi
echo "════════════════════════════════════════════════════════"
if [ $ERRORS -gt 0 ]; then
    exit 1
else
    exit 0
fi
