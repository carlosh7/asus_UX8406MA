#!/bin/bash
# ============================================================================
# deploy.sh — Despliegue repo → host en un solo comando
#
#   sudo ./scripts/deploy.sh            # despliega y reinicia servicios activos
#   sudo ./scripts/deploy.sh --diag     # + volcado de diagnóstico root
#   sudo ./scripts/deploy.sh --no-restart  # despliega sin reiniciar servicios
#
# Idempotente. Mantiene los mismos pasos que install.sh (listas duplicadas
# a propósito: deploy no debe ejecutar el instalador completo).
# ============================================================================
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BIN_DIR="/usr/local/bin"
DIAG=0; RESTART=1; NO_REINICIADOS=""
for arg in "$@"; do
    case "$arg" in
        --diag) DIAG=1 ;;
        --no-restart) RESTART=0 ;;
        *) echo "uso: $0 [--diag] [--no-restart]"; exit 1 ;;
    esac
done

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: ejecutar con sudo"; exit 1
fi

echo "== [1/7] Scripts -> $BIN_DIR =="
CORE_SCRIPTS="duo bk.py fn-lock.py wayland-display-mgr.py fnlock-toggle.sh zenbook-doctor.sh resume-display.sh resume-audio-repair.sh audio-amp-guard.sh"
SERVICE_SCRIPTS="auto-display.sh start.sh kb-light-cycle.sh toggle-bluetooth.sh setup-hotkeys.sh mic-boost.sh setup-displays.sh kb-backlight-unified.sh adaptive-brightness.sh thermal-monitor.sh audio-diagnose.sh audio-calibrate.sh wifi-diagnose.sh test_hardware.sh webcam-diagnose.sh webcam-optimize.sh bt-keyboard-mapper.py zenbook-config.sh suspend-backlight.sh nightlight.sh ssd-health.sh fn-lock.sh system-health.sh disk-monitor.sh weekly-maintenance.sh zzz-keyboard-light oled-protect.sh webcam-privacy.sh firmware-check.sh zenbook-health-check.sh zenbook-boot-test.sh touch-remap.sh setup-touch-wayland.sh amp-enable.sh zenbook-usb-net-on.sh zenbook-sudoers.sh setup-touch-x11.sh"
ALL_SCRIPTS=$(printf '%s\n%s\n' "$CORE_SCRIPTS" "$SERVICE_SCRIPTS" | tr ' ' '\n' | sort -u)
for script in $ALL_SCRIPTS; do
    if [ -f "$REPO_DIR/scripts/$script" ]; then
        install -m 755 "$REPO_DIR/scripts/$script" "$BIN_DIR/$script"
    fi
done
echo "  $(echo "$ALL_SCRIPTS" | wc -l) scripts desplegados"

echo "== [2/7] Daemon C (compilar + instalar) =="
make -C "$REPO_DIR/daemon" clean >/dev/null 2>&1 || true
make -C "$REPO_DIR/daemon" >/dev/null
make -C "$REPO_DIR/daemon" install >/dev/null
echo "  zenbook-duo + zenbook-sendkey compilados e instalados"

echo "== [3/7] Unidades systemd =="
install -m 644 "$REPO_DIR"/systemd/*.service /etc/systemd/system/
install -m 644 "$REPO_DIR"/systemd/*.timer /etc/systemd/system/ 2>/dev/null || true
# User= para las unidades que necesitan sesión gráfica (igual que install.sh)
if [ -n "${SUDO_USER:-}" ]; then
    for unit in zenbook-light-monitor mic-boost; do
        sed -i "/^\[Service\]/a User=$SUDO_USER\nGroup=$SUDO_USER" "/etc/systemd/system/$unit.service"
    done
fi
systemctl daemon-reload
echo "  unidades instaladas (permisos 644)"

echo "== [4/7] Servicios habilitados =="
SERVICES="zenbook-duo.service brightness-sync.service zenbook-light-monitor.service zenbook-thermal.service zenbook-adaptive-brightness.service zenbook-config.service battery-limit.service zenbook-nightlight.service zenbook-suspend-backlight.service zenbook-resume-display.service zenbook-audio-guard.service zenbook-presleep-light.service mic-boost.service zenbook-bt-keyboard.service"
for svc in $SERVICES; do
    systemctl enable "$svc" >/dev/null 2>&1 || true
done
# auto-display deshabilitado por diseño: duplica al daemon C (M7, ronda 6)
systemctl disable zenbook-auto-display.service >/dev/null 2>&1 || true
# Ronda 11: el hook 10c de audio se retira del cableado (lo sustituye el vigía
# zenbook-audio-guard); dos reparadores tocando los amps a la vez competirían.
# Script y unidad siguen instalados: rollback = enable + disable del vigía.
systemctl disable --now zenbook-resume-audio.service >/dev/null 2>&1 || true
# Vigía nuevo: arrancar ya (enable solo crea el enlace; el bucle de [5/7]
# reinicia únicamente lo que ya estaba activo)
systemctl enable --now zenbook-audio-guard.service >/dev/null 2>&1 || true
# Doctor: auto-validación/reparación periódica
systemctl enable --now zenbook-doctor.timer >/dev/null 2>&1 || true
echo "  servicios habilitados (auto-display deshabilitado: duplica al daemon C)"

if [ "$RESTART" -eq 1 ]; then
    echo "== [5/7] Reinicio de servicios que estaban activos =="
    for svc in $SERVICES; do
        if systemctl is-active "$svc" >/dev/null 2>&1; then
            # Ronda 12: un reinicio fallido se anota y se dice al final. Antes el
            # «Job for … failed» de systemctl pasaba entre líneas y el cierre
            # era un «LISTO» como si nada (21-dic: mic-boost.service).
            if systemctl restart "$svc"; then
                echo "  reiniciado: $svc"
            else
                echo "  ERROR: $svc no pudo reiniciarse — detalles: journalctl -u $svc -n 10"
                NO_REINICIADOS="$NO_REINICIADOS $svc"
            fi
        fi
    done
fi

echo "== [6/7] Permisos de configs del sistema =="
chmod 644 /etc/systemd/system/zenbook*.service /etc/systemd/system/{brightness-sync,battery-limit,mic-boost}.service 2>/dev/null || true
for f in /etc/logrotate.d/zenbook-duo.conf /etc/modprobe.d/xe-gpu-optimize.conf \
         /etc/sysctl.d/99-performance.conf /etc/tlp.d/01-zenbook.conf; do
    if [ -f "$f" ]; then chmod 644 "$f"; fi
done

# Ronda 10: sincronizar reglas udev y sysctl del repo (antes solo install.sh
# los copiaba → deriva repo↔host: el fix H6/sysctl y el helper usb-net
# nunca llegaban con deploy). Verificar cada regla antes de instalarla.
if command -v udevadm >/dev/null 2>&1; then
    for r in "$REPO_DIR"/config/udev/*.rules; do
        if udevadm verify "$r" >/dev/null 2>&1; then
            install -m 644 "$r" /etc/udev/rules.d/
        else
            echo "  AVISO: regla inválida, NO instalada: $(basename "$r")"
            udevadm verify "$r" || true
        fi
    done
    udevadm control --reload 2>/dev/null || true
    # Ronda 12 (N20): los nodos hidraw que ya existan (p. ej. el teclado suelto,
    # que BlueZ conserva entre reconexiones) cogen los permisos nuevos sin
    # esperar a que el dispositivo vuelva a aparecer
    udevadm trigger --action=add --subsystem-match=hidraw 2>/dev/null || true
fi
if ls "$REPO_DIR"/config/sysctl/*.conf >/dev/null 2>&1; then
    install -m 644 "$REPO_DIR"/config/sysctl/*.conf /etc/sysctl.d/
    sysctl --system >/dev/null 2>&1 || true
    echo "  sysctl del repo aplicado"
fi
# Ronda 10b: TLP también (otro hueco de sincronización como el sysctl)
if ls "$REPO_DIR"/config/tlp/*.conf >/dev/null 2>&1; then
    install -m 644 "$REPO_DIR"/config/tlp/*.conf /etc/tlp.d/
    systemctl restart tlp.service 2>/dev/null || tlp start >/dev/null 2>&1 || true
    echo "  TLP del repo aplicado y reiniciado"
fi
# Ronda 12 (M11): regla de sudo del brillo al día (la misma pieza que install.sh
# y el doctor; solo reescribe si las rutas de brillo del kernel cambiaron)
if "$BIN_DIR/zenbook-sudoers.sh" >/dev/null 2>&1; then
    echo "  sudoers de brillo al día"
else
    echo "  AVISO: no se pudo validar la regla de sudo (se conserva la anterior)"
fi

echo "== [7/7] Verificación rápida =="
systemctl --failed --no-legend | head -5
# El revisador imprime unas 60 líneas. Del despliegue interesan las que
# explican el veredicto (❌ y ⚠️) y el resumen: antes solo salían las 3 últimas,
# y el aviso o el error concreto quedaban sin verse.
HC_OUT=$("$BIN_DIR/zenbook-health-check.sh" 2>/dev/null || true)
printf '%s\n' "$HC_OUT" | grep -E '❌|⚠️|ℹ️|ALL CHECKS PASSED|PASSED with|FAILED:' || true

if [ "$DIAG" -eq 1 ]; then
    OUT=$(mktemp /tmp/zenbook-diag.XXXXXX)   # ruta impredecible: lo escribe root
    {
        # Ronda 10 (N1 ronda 9): reportar el driver REALMENTE enlazado a la
        # GPU y los parámetros de ESE módulo — la ronda 6c leía /sys/module/xe
        # mientras el host corría con i915 y el diagnóstico era inválido.
        echo "=== GPU driver (bound) ==="
        gpu_drv=$(basename "$(readlink -f /sys/bus/pci/devices/0000:00:02.0/driver 2>/dev/null)" 2>/dev/null || echo "?")
        echo "bound: $gpu_drv"
        if [ -n "$gpu_drv" ] && [ "$gpu_drv" != "?" ] && [ -d "/sys/module/$gpu_drv/parameters" ]; then
            for p in /sys/module/"$gpu_drv"/parameters/*; do echo "$(basename "$p")=$(cat "$p" 2>/dev/null)"; done | grep -E 'fbc|psr|sagv|ips|dc=|panel_replay' || true
        fi
        echo "=== xe params (si el módulo existe) ==="
        for p in /sys/module/xe/parameters/*; do echo "$(basename "$p")=$(cat "$p" 2>/dev/null)"; done | grep -E 'fbc|psr|sagv|ips|dc=|panel_replay' || true
        echo "=== tlp-stat -s ==="; tlp-stat -s 2>/dev/null | head -25 || true
        echo "=== nvme smart ==="; nvme smart-log /dev/nvme0 2>/dev/null | grep -E 'critical_warning|percentage_used|media_errors|unsafe_shutdowns' || echo "nvme-cli no instalado"
        echo "=== sudoers ==="; visudo -cf /etc/sudoers.d/zenbook-duo 2>&1 || true
        echo "=== backlights ==="; for bl in /sys/class/backlight/*/; do echo "$bl $(cat "$bl/brightness")/$(cat "$bl/max_brightness")"; done
    } > "$OUT" 2>&1 || true
    chmod 644 "$OUT" 2>/dev/null || true
    echo "Diagnóstico en $OUT"
fi

# El cierre dice lo que pasó: «LISTO» solo si todo se reinició y el revisador
# no marcó errores. Los scripts quedan desplegados en los dos casos.
if [ -n "$NO_REINICIADOS" ]; then
    echo "LISTO CON FALLOS: no se reiniciaron:$NO_REINICIADOS — revisar las líneas ❌ de arriba"
elif printf '%s\n' "$HC_OUT" | grep -q 'FAILED:'; then
    echo "LISTO CON FALLOS: el revisador de salud marcó errores — revisar las líneas ❌ de arriba"
else
    echo "LISTO"
fi
