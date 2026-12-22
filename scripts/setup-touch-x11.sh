#!/bin/bash
# ============================================================================
# Zenbook Duo - Touch Mapping Setup (X11)
# Applies correct touch transformation matrices for dual-screen
#
# ronda 12 (M12): el mapeo estaba INVERTIDO. Referencia verificada en hardware
# real: touch-remap.sh y config/99-touchscreen.conf —
#   04f3:425b = ELAN9008 = pantalla SUPERIOR -> eDP-1
#   04f3:425a = ELAN9009 = pantalla INFERIOR -> eDP-2
# ============================================================================

# Device IDs (may change after reboot, detect dynamically)
TOP_TOUCH=$(xinput list --id-only "ELAN9008:00 04F3:425B" 2>/dev/null)  # pantalla superior
BOT_TOUCH=$(xinput list --id-only "ELAN9009:00 04F3:425A" 2>/dev/null)  # pantalla inferior

if [ -z "$TOP_TOUCH" ] || [ -z "$BOT_TOUCH" ]; then
    echo "Touch devices not found"
    exit 1
fi

echo "Setting touch mapping..."
echo "  Top touch (ELAN9008, id=$TOP_TOUCH) -> eDP-1"
echo "  Bottom touch (ELAN9009, id=$BOT_TOUCH) -> eDP-2"

# Top touch: scale Y by 0.5 (top half of combined display)
xinput set-prop "$TOP_TOUCH" "Coordinate Transformation Matrix" \
    1.0 0.0 0.0 0.0 0.5 0.0 0.0 0.0 1.0

# Bottom touch: scale Y by 0.5 + offset 0.5 (bottom half)
xinput set-prop "$BOT_TOUCH" "Coordinate Transformation Matrix" \
    1.0 0.0 0.0 0.0 0.5 0.5 0.0 0.0 1.0

echo "Touch mapping applied"
