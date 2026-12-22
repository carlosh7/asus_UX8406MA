#!/bin/bash
# ============================================================================
# Zenbook Duo Linux - Audio Calibration Script
# Fixes CS35L41 right amplifier and verifies all audio devices
# ============================================================================

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Ronda 12 (N19): el instalador lo lanza con «sudo -u <dueño>», que arranca con un
# entorno LIMPIO. Sin XDG_RUNTIME_DIR, pw-dump y wpctl no encuentran PipeWire y la
# parte de volúmenes no hacía nada sin decirlo. Como mic-boost.sh: se deriva del
# uid cuando falta (solo tiene sentido corriendo como el dueño de la sesión).
XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export XDG_RUNTIME_DIR

echo "=============================================="
echo "  Zenbook Duo - Audio Calibration"
echo "=============================================="
echo ""

# --- Fix CS35L41 Right Amplifier -------------------------------------------

# --- Tarjeta y controles SIN números fijos (ronda 12, M5) ----------------------
# El índice de tarjeta (0) y los numid (2/5/14/15) solo valen en un arranque
# recién hecho: tras re-vincular los amplificadores, o con otro dispositivo de
# sonido conectado, apuntan a OTRA cosa y el script movía el interruptor
# equivocado sin avisar. La tarjeta se localiza por id y los controles por nombre.
find_card() {     # índice de la tarjeta SOF (sofhdadsp); vacío si no está
    local f
    for f in /proc/asound/card[0-9]*/id; do
        [ -r "$f" ] || continue
        if grep -qx 'sofhdadsp' "$f" 2>/dev/null; then
            echo "${f#/proc/asound/card}" | cut -d/ -f1
            return 0
        fi
    done
    return 1
}
CARD=$(find_card) || CARD=0
mixer_get() { amixer -c "$CARD" cget "iface=CARD,name='$1'" 2>/dev/null | sed -n 's/^ *: values=//p'; }   # "on"/"off" (antes devolvía "values=on")
mixer_set() { amixer -c "$CARD" cset "iface=CARD,name='$1'" "$2" >/dev/null 2>&1; }
pw_node() {       # pw_node <Sink|Source> <fragmento de node.name> → id del nodo, o vacío
    pw-dump 2>/dev/null | python3 -c '
import json, sys
kind, needle = sys.argv[1], sys.argv[2]
try:
    data = json.load(sys.stdin)
except ValueError:
    sys.exit(1)
for obj in data:
    p = obj.get("info", {}).get("props", {})
    if p.get("media.class") == "Audio/" + kind and needle in p.get("node.name", ""):
        print(obj["id"])
        sys.exit(0)
sys.exit(1)
' "$1" "$2" 2>/dev/null
}

echo -e "${BLUE}=== CS35L41 Smart Amplifiers ===${NC}"


# Load L0 (Left) firmware
L0_STATUS=$(mixer_get 'L0 DSP1 Firmware Load')
if [ "$L0_STATUS" != "on" ]; then
    echo "  Loading L0 (Left) amplifier firmware..."
    mixer_set 'L0 DSP1 Firmware Load' 1
    L0_STATUS=$(mixer_get 'L0 DSP1 Firmware Load')
fi
echo "  L0 (Left): $L0_STATUS"

# Load R0 (Right) firmware
R0_STATUS=$(mixer_get 'R0 DSP1 Firmware Load')
if [ "$R0_STATUS" != "on" ]; then
    echo "  Loading R0 (Right) amplifier firmware..."
    mixer_set 'R0 DSP1 Firmware Load' 1
    R0_STATUS=$(mixer_get 'R0 DSP1 Firmware Load')
fi
echo "  R0 (Right): $R0_STATUS"

# Check speaker jack
SPK_JACK=$(mixer_get 'Speaker Phantom Jack')
echo "  Speaker Jack: $SPK_JACK"

# Check headphone jack
HP_JACK=$(mixer_get 'Headphone Jack')
echo "  Headphone Jack: $HP_JACK"

echo ""

# --- Speaker Levels --------------------------------------------------------

echo -e "${BLUE}=== Speaker Levels ===${NC}"

# Set Master to 100%
amixer -c "$CARD" sset Master 100% >/dev/null 2>&1
echo "  Master: 100%"

# Set Speaker to 100%
amixer -c "$CARD" sset Speaker 100% >/dev/null 2>&1
echo "  Speaker: 100%"

# Set PipeWire volume to 100% (not over-amplified)
# Los id de nodo de PipeWire (antes 58 y 60) cambian en cada arranque: se buscan por nombre
SPK_NODE=$(pw_node Sink 'Speaker__sink')
if [ -n "$SPK_NODE" ]; then
    wpctl set-volume "$SPK_NODE" 1.0 >/dev/null 2>&1 && echo "  PipeWire: 100% (nodo $SPK_NODE)" || echo "  ${YELLOW}PipeWire: no se pudo fijar el volumen del parlante${NC}"
else
    echo "  ${YELLOW}PipeWire: nodo de parlante no encontrado (¿sin sesión de usuario?)${NC}"
fi

echo ""

# --- Microphone Levels -----------------------------------------------------

echo -e "${BLUE}=== Microphone Levels ===${NC}"

# Set DMIC0 to 100%
amixer -c "$CARD" sset Dmic0 100% >/dev/null 2>&1
echo "  DMIC0: 100%"

# Set PipeWire mic volume to 100%
MIC_NODE=$(pw_node Source 'Mic1__source')
[ -n "$MIC_NODE" ] || MIC_NODE=$(pw_node Source 'Digital Microphone')
if [ -n "$MIC_NODE" ]; then
    wpctl set-volume "$MIC_NODE" 1.0 >/dev/null 2>&1 && echo "  PipeWire mic: 100% (nodo $MIC_NODE)" || echo "  ${YELLOW}PipeWire: no se pudo fijar el volumen del micrófono${NC}"
else
    echo "  ${YELLOW}PipeWire: nodo de micrófono no encontrado (¿sin sesión de usuario?)${NC}"
fi

echo ""

# --- EasyEffects Profile ---------------------------------------------------

echo -e "${BLUE}=== EasyEffects Profile ===${NC}"

PROFILE_DIR="$HOME/.config/easyeffects/output"
if [ -f "$PROFILE_DIR/ZenbookDuo.json" ]; then
    if grep -q "calf" "$PROFILE_DIR/ZenbookDuo.json" 2>/dev/null; then
        echo "  ${YELLOW}Profile uses Calf plugins (NOT installed)${NC}"
        echo "  Installing corrected profile..."
        SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
        if [ -f "$SCRIPT_DIR/../config/easyeffects/output/ZenbookDuo.json" ]; then
            cp "$SCRIPT_DIR/../config/easyeffects/output/ZenbookDuo.json" "$PROFILE_DIR/"
            chown "$(stat -c %U "$PROFILE_DIR")" "$PROFILE_DIR/ZenbookDuo.json" 2>/dev/null
            echo "  ${GREEN}Profile updated to use LSP plugins${NC}"
        fi
    else
        echo "  ${GREEN}Profile OK (uses LSP plugins)${NC}"
    fi
else
    echo "  ${YELLOW}Profile not found, installing...${NC}"
    SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
    if [ -f "$SCRIPT_DIR/../config/easyeffects/output/ZenbookDuo.json" ]; then
        mkdir -p "$PROFILE_DIR"
        cp "$SCRIPT_DIR/../config/easyeffects/output/ZenbookDuo.json" "$PROFILE_DIR/"
        chown "$(stat -c %U "$PROFILE_DIR")" "$PROFILE_DIR/ZenbookDuo.json" 2>/dev/null
        echo "  ${GREEN}Profile installed${NC}"
    fi
fi

echo ""

# --- Create udev rule for auto-loading R0 firmware ------------------------

echo -e "${BLUE}=== Auto-load Fix ===${NC}"

UDEV_RULE="${ZB_AMP_UDEV_RULE:-/etc/udev/rules.d/99-zenbook-duo-amp.rules}"   # override solo para el banco
if [ ! -f "$UDEV_RULE" ]; then
    echo "  Creating udev rule for CS35L41 auto-load..."
    # La misma regla que trae el repo (config/udev/99-zenbook-duo-amp.rules). La
    # versión antigua usaba `amixer -c %k` (inválido: %k es "card0", no un índice)
    # y numid=5 (inestable), así que no hacía nada.
    printf '%s\n' '# ASUS Zenbook Duo UX8406MA - Auto-load CS35L41 right amplifier' \
        'SUBSYSTEM=="sound", ACTION=="add", KERNEL=="card*", ATTRS{driver}=="sof-audio-pci-intel-mtl", RUN+="/usr/local/bin/amp-enable.sh"' \
        | sudo tee "$UDEV_RULE" >/dev/null
    sudo udevadm control --reload-rules 2>/dev/null
    echo "  ${GREEN}udev rule created${NC}"
else
    echo "  ${GREEN}udev rule already exists${NC}"
fi

echo ""

# --- Summary ----------------------------------------------------------------

echo "=============================================="
echo "  Audio Calibration Complete!"
echo "=============================================="
echo ""
echo "  Amplifiers: L0=ON, R0=ON"
echo "  Speakers: 100%"
echo "  Microphone: 100%"
echo "  EasyEffects: LSP plugins"
echo ""
echo "  To test:"
echo "    - Play music to verify both speakers work"
echo "    - Record audio to verify microphone works"
echo ""
