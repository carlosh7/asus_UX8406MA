#!/bin/bash
# ============================================================================
# resume-audio-repair.sh — re-inicializa los amplificadores CS35L41 al despertar
#
# Ronda 10c: los amps de sonido fallan su encendido (PUP_DONE timeout) en
# resumes — 226 fallos solo en nov-2026; incidente visible 2026-11-06
# (parlantes mudos). El driver cs35l41-hda viene built-in: la única vía de
# re-probe es unbind/bind por sysfs (lo que curó al usuario manualmente).
#
# Corre como root en cada despertar (zenbook-resume-audio.service):
#   1. mira el kernel log del último WINDOW s; sin fallos PUP → no-op
#   2. con fallos → unbind/bind de los 2 amps; verifica; 1 reintento
#   3. notifica al usuario gráfico el resultado
# Testable: RA_SYSFS + PATH-stubs de journalctl/logger/sudo (test-resume-audio.sh)
# ============================================================================
set -u

WINDOW="${RA_WINDOW:-90}"                    # segundos hacia atrás en kernel log
SYSFS="${RA_SYSFS:-/sys/bus/spi/drivers}"
DRIVER="${RA_DRIVER:-cs35l41-hda}"
DEVICES="${RA_DEVICES:-spi0-CSC3551:00-cs35l41-hda.0 spi0-CSC3551:00-cs35l41-hda.1}"
SETTLE="${RA_SETTLE:-3}"                     # espera a que el kernel registre el despertar
REBIND_WAIT="${RA_REBIND_WAIT:-2}"           # pausa entre unbind y bind
PROBE_WAIT="${RA_PROBE_WAIT:-6}"             # espera tras re-probe antes de verificar

sleep "$SETTLE"

failures_before=$(journalctl -k --no-pager --since "-${WINDOW}s" 2>/dev/null | grep -c "PUP_DONE_MASK")
if [ "$failures_before" -eq 0 ]; then
    logger -t resume-audio "OK: sin fallos de encendido de amps tras el despertar"
    exit 0
fi
logger -t resume-audio "AVISO: $failures_before fallos PUP de amps tras despertar — re-inicializando"

# usuario gráfico (uid+nombre) para notificar — dinámico, sin hardcodes
row=$(loginctl list-sessions --no-legend 2>/dev/null | awk '$4=="seat0"{print $2, $3; exit}')
uid="${row%% *}"; user="${row##* }"
notify_user() {
    [ -n "$user" ] || return 0
    sudo -u "$user" env DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
        XDG_RUNTIME_DIR="/run/user/$uid" \
        notify-send -t 6000 -u critical -a 'Zenbook Duo' "$1" "$2" 2>/dev/null
}

attempt() {
    for dev in $DEVICES; do
        echo "$dev" >> "$SYSFS/$DRIVER/unbind" 2>/dev/null
    done
    sleep "$REBIND_WAIT"
    for dev in $DEVICES; do
        echo "$dev" >> "$SYSFS/$DRIVER/bind" 2>/dev/null
    done
}

attempt
sleep "$PROBE_WAIT"
after=$(journalctl -k --no-pager --since "-${WINDOW}s" 2>/dev/null | grep -c "PUP_DONE_MASK")
if [ "$after" -le "$failures_before" ]; then
    logger -t resume-audio "REPARADO: amps re-inicializados (fallos antes=$failures_before después=$after)"
    notify_user "Sonido reparado" "Los amplificadores fallaron al despertar y se re-inicializaron."
    exit 0
fi

attempt
sleep "$PROBE_WAIT"
final=$(journalctl -k --no-pager --since "-${WINDOW}s" 2>/dev/null | grep -c "PUP_DONE_MASK")
if [ "$final" -le "$failures_before" ]; then
    logger -t resume-audio "REPARADO (2º intento): amps re-inicializados"
    notify_user "Sonido reparado" "Amplificadores re-inicializados tras despertar (2º intento)."
else
    logger -t resume-audio "FALLO: amps siguen sin encender (fallos=$final) — si no hay sonido, reiniciar"
    notify_user "Sonido sin reparar" "Los amplificadores no respondieron tras despertar. Si no hay sonido, reinicia el equipo."
fi
