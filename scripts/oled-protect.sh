#!/bin/bash
# ============================================================================
# Zenbook Duo - OLED Burn-in Protection
# v3: Fixed sleep settings, disabled notification beeps
# v4 ronda 12 (B2):
# - el método dbus-send SetIdletime NO existe en Mutter: se usa el ajuste real
#   gsettings org.gnome.desktop.session idle-delay (uint32)
# - el instalador invoca con sudo -u (entorno vacío): se reconstruye el bus de
#   sesión; si no hay socket, error y salida (no seguir mintiendo)
# - cada "configured/enabled" refleja el código de salida real de gsettings
# - --dry-run: imprime las órdenes sin ejecutar nada
# ============================================================================

LOG_FILE="${OLED_PROTECT_LOG:-/var/log/oled-protect.log}"
DRY_RUN=0
if [ "${1:-}" = "--dry-run" ]; then
    DRY_RUN=1
    LOG_FILE="/dev/stdout"
fi

log_msg() {
    echo "[$(date '+%H:%M:%S')] $1" >> "$LOG_FILE" 2>/dev/null || true
}

# --- Entorno de sesión (ronda 12) --------------------------------------------
# sudo vacía el entorno: sin XDG_RUNTIME_DIR ni bus, gsettings no llega a la
# sesión del usuario y las escrituras se pierden calladas.
if [ -z "${XDG_RUNTIME_DIR:-}" ] || [ ! -S "${XDG_RUNTIME_DIR}/bus" ]; then
    XDG_RUNTIME_DIR="/run/user/$(id -u)"
    export XDG_RUNTIME_DIR
fi
DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=${XDG_RUNTIME_DIR}/bus}"
export DBUS_SESSION_BUS_ADDRESS
if [ ! -S "${XDG_RUNTIME_DIR}/bus" ]; then
    echo "ERROR: sin bus de sesión en ${XDG_RUNTIME_DIR}/bus; no se puede configurar la sesión del usuario (¿XDG_RUNTIME_DIR correcto?)." >&2
    exit 1
fi

echo "OLED Burn-in Protection starting..."

GS_FAILS=0
# ronda 12: ejecuta gsettings y devuelve su código real; en dry-run solo imprime
gs() {
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY-RUN: gsettings $*"
        return 0
    fi
    if gsettings "$@" 2>/dev/null; then
        return 0
    fi
    log_msg "FALLO gsettings: $*"
    GS_FAILS=$((GS_FAILS + 1))
    return 1
}

# 1. Set idle timeout to 5 minutes (300 seconds)
# ronda 12 (B2): ajuste real de GNOME (el dbus-send SetIdletime no existe)
if gs set org.gnome.desktop.session idle-delay uint32 300; then
    log_msg "Idle delay set to 300s"
else
    log_msg "Idle delay NO configurado (gsettings falló)"
fi

# 2. Enable screen lock
if gs set org.gnome.desktop.screensaver lock-enabled true && \
   gs set org.gnome.desktop.screensaver lock-delay uint32 0; then
    log_msg "Screen lock enabled"
else
    log_msg "Screen lock NO configurado (gsettings falló)"
fi

# 3. Enable automatic suspend (AC: 15 min, Battery: 10 min)
if gs set org.gnome.settings-daemon.plugins.power sleep-inactive-ac-timeout 900 && \
   gs set org.gnome.settings-daemon.plugins.power sleep-inactive-battery-timeout 600 && \
   gs set org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type 'suspend' && \
   gs set org.gnome.settings-daemon.plugins.power sleep-inactive-battery-type 'suspend' && \
   gs set org.gnome.settings-daemon.plugins.power lid-close-suspend-with-external-monitor true; then
    log_msg "Auto-suspend configured (15min AC, 10min battery)"
else
    log_msg "Auto-suspend NO configurado (gsettings falló)"
fi

# 4. Set dark theme (reduces OLED power and burn-in)
if gs set org.gnome.desktop.interface color-scheme 'prefer-dark'; then
    log_msg "Dark theme enabled"
else
    log_msg "Dark theme NO configurado (gsettings falló)"
fi

# 5. Enable Night Light (reduces blue light)
if gs set org.gnome.settings-daemon.plugins.color night-light-enabled true && \
   gs set org.gnome.settings-daemon.plugins.color night-light-temperature uint32 3500; then
    log_msg "Night Light enabled (3500K)"
else
    log_msg "Night Light NO configurado (gsettings falló)"
fi

# 6. Disable notification sounds (prevent beeps from Bluetooth reconnections)
if gs set org.gnome.desktop.sound event-sounds false && \
   gs set org.gnome.desktop.sound input-feedback-sounds false; then
    log_msg "Notification sounds disabled (prevent beeps)"
else
    log_msg "Notification sounds NO desactivados (gsettings falló)"
fi

if [ "$GS_FAILS" -gt 0 ]; then
    echo "OLED protection FAILED: $GS_FAILS ajuste(s) no aplicados (ver $LOG_FILE)."
    exit 1
fi

echo "OLED protection configured."
echo "  - Idle timeout: 5 minutes"
echo "  - Screen lock: enabled"
echo "  - Auto-suspend: 15min (AC), 10min (battery)"
echo "  - Sleep type: suspend"
echo "  - Lid close: suspend (even with external monitor)"
echo "  - Dark theme: enabled"
echo "  - Night Light: enabled (3500K)"
echo "  - Notification sounds: DISABLED"
