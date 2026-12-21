#!/bin/bash
# ============================================================================
# Zenbook Duo - Enable CS35L41 right amplifier firmware load
# Detects the sound card dynamically (works regardless of card index)
#
# Ronda 11 (2026-12-21): el control se busca POR NOMBRE (y con su interfaz
# CARD, que es donde viven los controles de los amps). El numid=5 original
# solo coincide en un arranque recién hecho (los 6 controles de los amps nacen
# primero); tras re-vincular amps o re-crear la tarjeta los numid cambian y el
# script escribía en otro control —o en ninguno—. Idempotente: solo escribe si
# el control existe y está apagado.
# ============================================================================

# Find the card exposing the Smart Amplifier / sof-hda-dsp driver
CARD=""
for c in /proc/asound/card*/id; do
    [ -e "$c" ] || continue
    id=$(cat "$c" 2>/dev/null)
    if [ "$id" = "sofhdadsp" ]; then
        CARD=$(basename "$(dirname "$c")" | sed 's/card//')
        break
    fi
done

if [ -z "$CARD" ]; then
    CARD=0
fi

# Enable the right amp firmware load control by NAME (numid is not stable)
CTRL="iface=CARD,name='R0 DSP1 Firmware Load'"
cur=$(amixer -c "$CARD" cget "$CTRL" 2>/dev/null | grep -E ': values=' | head -1)
case "$cur" in
    *values=on*) exit 0 ;;   # ya estaba cargado: nada que hacer
    *values=off*) amixer -c "$CARD" cset "$CTRL" 1 >/dev/null 2>&1 ;;
esac
# sin "values=" → el control no existe todavía (amps sin vincular): nada que hacer
exit 0
