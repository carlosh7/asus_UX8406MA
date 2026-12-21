#!/bin/bash
# Toggle Bluetooth status
#
# Ronda 11 (2026-12-21): 2-3 s después de despertar, con la tapa abriéndose, el
# teclado del Zenbook suelta una F10 fantasma (2-nov 16:04:24 y 21-dic 14:13:04
# en el journal) y este script apagaba el Bluetooth sin que nadie lo pidiera.
# Llega por DOS caminos: el mapeador (que ya la ignora en su ventana de gracia)
# y el atajo de GNOME custom2, que sigue vivo con la sesión desbloqueada.
# Defensa aquí, válida para ambos: no conmutar si el sistema acaba de despertar.
#
# El aviso solo se envía si hay bus de sesión: lanzado por el mapeador (root,
# sin bus) su notify-send moría con getpwuid_r — el mapeador manda el suyo.
# La última línea de salida es "estado=on|off|ignorada" (la lee el mapeador).

RESUME_GRACE="${BT_RESUME_GRACE:-20}"   # s tras despertar en que una F10 se tiene por fantasma

# ¿Cuándo terminó el último sueño? (suspend / hibernar / híbrido)
woke=0
for tgt in suspend.target hibernate.target hybrid-sleep.target; do
    ts=$(systemctl show "$tgt" -p ActiveExitTimestamp --value 2>/dev/null)
    [ -n "$ts" ] && [ "$ts" != "n/a" ] || continue
    e=$(date -d "$ts" +%s 2>/dev/null) || continue
    [ "$e" -gt "$woke" ] && woke="$e"
done
since=$(( $(date +%s) - woke ))
if [ "$woke" -gt 0 ] && [ "$since" -lt "$RESUME_GRACE" ]; then
    logger -t zenbook-bt-toggle -- "F10 ignorada: el sistema despertó hace ${since}s (tecla fantasma)" 2>/dev/null || true
    echo "estado=ignorada"
    exit 0
fi

STATUS=$(rfkill list bluetooth | grep "Soft blocked: yes")

if [ -n "$STATUS" ]; then
    rfkill unblock bluetooth
    STATE="on"; ICON="bluetooth-active"; TXT="Activado"
else
    rfkill block bluetooth
    STATE="off"; ICON="bluetooth-offline"; TXT="Desactivado"
fi
# Rastro de quién conmutó (el atajo de GNOME y el mapeador pueden llegar los dos)
logger -t zenbook-bt-toggle -- "estado=$STATE por $(id -un) (pid $$)" 2>/dev/null || true
echo "estado=$STATE"
if [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
    notify-send -i "$ICON" "Bluetooth" "$TXT"
fi
exit 0
