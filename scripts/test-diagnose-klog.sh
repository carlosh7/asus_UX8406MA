#!/bin/bash
# ============================================================================
# test-diagnose-klog.sh — los diagnósticos ya no se dan por buenos sin poder
# mirar (ronda 12, B10 + M9)
#
# Dos defectos en los diagnósticos:
#   - con kernel.dmesg_restrict=1 (el valor por defecto en Ubuntu) un usuario
#     normal no puede leer dmesg: webcam y WiFi respondían «sin errores»
#     porque no habían podido mirar. Ahora prueban journalctl -k primero y, si
#     tampoco pueden, lo dicen;
#   - el conteo `grep -c … || echo "0"` produce «0\n0» cuando no hay
#     coincidencias y rompía la comparación numérica (webcam, test de arranque).
# Stubs por PATH: journalctl, dmesg, apt, sleep, systemctl, v4l2-ctl. Nada se
# escribe en el sistema y la cámara real no se enciende.
# Uso: ./test-diagnose-klog.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
export T
# journalctl: imprime $T/klog (si existe) con el código $T/klog.rc; dmesg igual con $T/dlog
cat > "$T/bin/journalctl" <<'STUB'
#!/bin/bash
[ -e "$T/klog" ] && cat "$T/klog"
[ -e "$T/klog.rc" ] && exit "$(cat "$T/klog.rc")"
exit 0
STUB
cat > "$T/bin/dmesg" <<'STUB'
#!/bin/bash
[ -e "$T/dlog" ] && cat "$T/dlog"
exit 1
STUB
printf '#!/bin/sh\ncat "$T/apt"\n[ -e "$T/apt.rc" ] && exit "$(cat "$T/apt.rc")"\nexit 0\n' > "$T/bin/apt"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"
printf '#!/bin/sh\necho active\nexit 0\n' > "$T/bin/systemctl"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/v4l2-ctl"      # así la cámara real no captura nada
chmod +x "$T/bin/"*

# diario <sin|limpio|errores>: diario del kernel que «journalctl» devuelve
diario() {
    rm -f "$T/klog" "$T/klog.rc" "$T/dlog"
    case "$1" in
        sin)     echo 1 > "$T/klog.rc" ;;          # ni journalctl ni dmesg dejan mirar
        limpio)  printf 'dic 21 10:00:00 Maverick kernel: usb 3-2: new device\n' > "$T/klog" ;;
        errores) printf '%s\n' 'dic 21 10:00:00 Maverick kernel: usb 3-2: new device' \
                 'dic 21 10:00:01 Maverick kernel: uvcvideo: error opening device' \
                 'dic 21 10:00:02 Maverick kernel: uvcvideo 1-3: fail to stream' \
                 'dic 21 10:00:03 Maverick kernel: iwlwifi 0000:00:14.3: firmware failed' > "$T/klog" ;;
    esac
}
corre() { env PATH="$T/bin:/usr/bin:/bin" bash "$1" 2>&1 | sed 's/\x1b\[[0-9;]*m//g'; }
ve() { if printf '%s\n' "$1" | command grep -q -- "$2"; then echo sí; else echo no; fi; }

# --- webcam-diagnose.sh ----------------------------------------------------------------------
out=$(diario sin; corre ./webcam-diagnose.sh)
check "W1 webcam: sin poder leer el diario no dice «sin errores»" "no" "$(ve "$out" 'No UVC errors in kernel log')"
check "W1 webcam: avisa de que no pudo mirar" "sí" "$(ve "$out" 'no se pudo leer el diario del kernel')"
out=$(diario limpio; corre ./webcam-diagnose.sh)
check "W2 webcam: diario limpio → sin errores, sin romper la comparación" "sí" "$(ve "$out" 'No UVC errors in kernel log')"
check "W2 webcam: sin «integer expression expected»" "no" "$(ve "$out" 'integer expression expected')"
check "W2 webcam: llega al resumen" "sí" "$(ve "$out" 'Results:')"
out=$(diario errores; corre ./webcam-diagnose.sh)
check "W3 webcam: cuenta los errores (2, no 0 ni 0\\n0)" "sí" "$(ve "$out" 'Found 2 UVC error messages')"
check "W3 webcam: no se cuela el del WiFi" "no" "$(ve "$out" 'iwlwifi')"

# --- wifi-diagnose.sh ------------------------------------------------------------------------
out=$(diario sin; corre ./wifi-diagnose.sh)
check "F1 wifi: sin poder leer el diario avisa" "sí" "$(ve "$out" 'no se pudo leer el diario del kernel')"
out=$(diario limpio; corre ./wifi-diagnose.sh)
check "F2 wifi: diario limpio llega al resumen sin romperse" "sí" "$(ve "$out" 'Results:')"
check "F2 wifi: sin «integer expression expected»" "no" "$(ve "$out" 'integer expression expected')"
out=$(diario errores; corre ./wifi-diagnose.sh)
check "F3 wifi: cuenta los mensajes iwlwifi (1)" "sí" "$(ve "$out" 'Found 1 iwlwifi-related kernel messages')"

# --- zenbook-boot-test.sh: el conteo de paquetes pendientes ----------------------------------
printf 'Listing... Done\n' > "$T/apt"
out=$(corre ./zenbook-boot-test.sh)
check "B1 arranque: sistema al día" "sí" "$(ve "$out" 'System up to date')"
check "B1 arranque: sin «integer expression expected»" "no" "$(ve "$out" 'integer expression expected')"
printf 'Listing... Done\nlinux-generic/noble 1 amd64 upgradable,installable\nfwupd/noble 2 amd64 upgradable,installable\n' > "$T/apt"
out=$(corre ./zenbook-boot-test.sh)
check "B2 arranque: 2 paquetes pendientes" "sí" "$(ve "$out" '2 paquete(s) pendientes')"
printf 'E: Could not get lock /var/lib/dpkg/lock-frontend\n' > "$T/apt"; echo 100 > "$T/apt.rc"
out=$(corre ./zenbook-boot-test.sh)
check "B3 arranque: apt no responde → no dice «todo al día»" "no" "$(ve "$out" 'System up to date')"
check "B3 arranque: dice que no pudo consultar apt" "sí" "$(ve "$out" 'no se pudo consultar apt')"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
