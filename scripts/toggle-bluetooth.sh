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
# La última línea de salida es "estado=on|off|ignorada|error" (la lee el mapeador).
#
# Ronda 12 (M4): se comprueba el estado REAL después de conmutar. Antes se
# anunciaba "estado=on|off" por suposición: si rfkill no podía (otra distro sin
# acceso a /dev/rfkill, o bloqueo por hardware) el atajo mentía. Si el cambio
# directo no surte efecto se reintenta con `sudo -n`, cubierto por la regla
# NOPASSWD que crea el instalador (/usr/sbin/rfkill block|unblock bluetooth).

RESUME_GRACE="${BT_RESUME_GRACE:-20}"   # s tras despertar en que una F10 se tiene por fantasma
RFKILL="${ZB_RFKILL:-rfkill}"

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

trace() { logger -t zenbook-bt-toggle -- "$*" 2>/dev/null || true; }
# ¿Algún interruptor de Bluetooth está bloqueado por software?
bt_soft_blocked() { "$RFKILL" list bluetooth 2>/dev/null | grep -q "Soft blocked: yes"; }
# ¿Hay adaptador? ¿Está encendido? (bluetoothctl habla con el bus del sistema:
# funciona igual como root desde el mapeador que como el usuario del atajo)
adapter_present() { bluetoothctl show 2>/dev/null | grep -q "^Controller "; }
adapter_powered() { bluetoothctl show 2>/dev/null | grep -q "Powered: yes"; }
# block|unblock: directo y, si no, con la regla NOPASSWD del instalador
rfkill_set() {
    "$RFKILL" "$1" bluetooth >/dev/null 2>&1 && return 0
    trace "rfkill directo falló ($1): reintentando con sudo -n"
    sudo -n /usr/sbin/rfkill "$1" bluetooth >/dev/null 2>&1
}

if ! "$RFKILL" list bluetooth >/dev/null 2>&1; then
    trace "ERROR: no se puede leer el estado de rfkill (¿permisos sobre /dev/rfkill?)"
    echo "estado=error"
    exit 1
fi

WANT="block"; STATE="off"; ICON="bluetooth-offline"; TXT="Desactivado"
if bt_soft_blocked; then
    WANT="unblock"; STATE="on"; ICON="bluetooth-active"; TXT="Activado"
fi
rfkill_set "$WANT"

# Estado real de rfkill; no es instantáneo (hasta 2 s)
i=0
while [ "$i" -lt 10 ]; do
    if [ "$WANT" = "block" ]; then bt_soft_blocked && break; else ! bt_soft_blocked && break; fi
    i=$((i + 1)); sleep 0.2
done
if { [ "$WANT" = "block" ] && ! bt_soft_blocked; } || { [ "$WANT" = "unblock" ] && bt_soft_blocked; }; then
    trace "ERROR: rfkill $WANT bluetooth no surtió efecto por $(id -un) (pid $$)"
    echo "estado=error"
    exit 1
fi

# Encender DE VERDAD: desbloquear no enciende el adaptador (medido el 21-dic:
# tras block + unblock, `bluetoothctl show` sigue en "Powered: no" hasta que
# alguien hace `power on`).
if [ "$WANT" = "unblock" ] && adapter_present && ! adapter_powered; then
    bluetoothctl power on >/dev/null 2>&1
    i=0
    while [ "$i" -lt 10 ] && ! adapter_powered; do i=$((i + 1)); sleep 0.3; done
fi
if adapter_present; then
    if { [ "$WANT" = "unblock" ] && ! adapter_powered; } || { [ "$WANT" = "block" ] && adapter_powered; }; then
        trace "ERROR: Bluetooth $([ "$WANT" = unblock ] && echo 'sigue apagado' || echo 'sigue encendido') tras conmutar, por $(id -un) (pid $$)"
        echo "estado=error"
        exit 1
    fi
fi
# Rastro de quién conmutó (el atajo de GNOME y el mapeador pueden llegar los dos)
trace "estado=$STATE por $(id -un) (pid $$)"
echo "estado=$STATE"
if [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
    notify-send -i "$ICON" "Bluetooth" "$TXT"
fi
exit 0
