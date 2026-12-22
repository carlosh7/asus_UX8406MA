# Project Structure

> Generado automáticamente desde el árbol real: no editar a mano. Al mover,
> añadir o retirar archivos, ejecutar `python3 scripts/gen-structure.py`.

```
asus_UX8406MA/
├── .github/
│   ├── ISSUE_TEMPLATE/
│   │   ├── bug_report.yml
│   │   └── feature_request.yml
│   └── workflows/
│       └── lint.yml
├── config/
│   ├── easyeffects/
│   │   └── output/
│   │       ├── ZenbookDuo-Spatial.json
│   │       └── ZenbookDuo.json
│   ├── logrotate/
│   │   └── zenbook-duo.conf
│   ├── modprobe/
│   │   └── xe-gpu-optimize.conf
│   ├── ssh/
│   │   └── 99-hardened.conf
│   ├── sysctl/
│   │   └── 99-performance.conf
│   ├── tlp/
│   │   └── 01-zenbook.conf
│   ├── udev/
│   │   ├── 50-usb-power-management.rules
│   │   ├── 99-zenbook-duo-amp.rules
│   │   ├── 99-zenbook-keyboard-bt.rules
│   │   ├── 99-zenbook-keyboard.rules
│   │   ├── 99-zenbook-npu.rules
│   │   └── 99-zenbook-usb-net.rules
│   ├── 50unattended-upgrades
│   └── 99-touchscreen.conf
├── daemon/
│   ├── conf/
│   │   └── zenbook-duo.conf
│   ├── src/
│   │   ├── main.c
│   │   └── zenbook-sendkey.c
│   └── Makefile
├── docs/
│   ├── gpu-experiment-psr-data.csv
│   ├── GPU-EXPERIMENT-PSR.md
│   ├── HARDWARE.md
│   ├── INSTALL.md
│   ├── SWEEP-2026-12-21.md
│   ├── SYSTEM-HARDENING.md
│   ├── THERMAL-STRESS-RESULTS.md
│   ├── thermal-trace-2026-12-21.csv
│   ├── TROUBLESHOOTING.md
│   └── USAGE.md
├── install/
│   ├── install.sh
│   └── uninstall.sh
├── scripts/
│   ├── adaptive-brightness.sh
│   ├── amp-enable.sh
│   ├── audio-amp-guard.sh
│   ├── audio-calibrate.sh
│   ├── audio-diagnose.sh
│   ├── auto-display.sh
│   ├── bk.py
│   ├── bt-keyboard-mapper.py
│   ├── deploy.sh
│   ├── disk-monitor.sh
│   ├── duo
│   ├── firmware-check.sh
│   ├── fn-lock.py
│   ├── fn-lock.sh
│   ├── fnlock-toggle.sh
│   ├── gen-structure.py
│   ├── kb-backlight-unified.sh
│   ├── kb-light-cycle.sh
│   ├── mic-boost.sh
│   ├── nightlight.sh
│   ├── oled-protect.sh
│   ├── resume-audio-repair.sh
│   ├── resume-display.sh
│   ├── setup-displays.sh
│   ├── setup-hotkeys.sh
│   ├── setup-touch-wayland.sh
│   ├── setup-touch-x11.sh
│   ├── ssd-health.sh
│   ├── start.sh
│   ├── suspend-backlight.sh
│   ├── system-health.sh
│   ├── test-adaptive-brightness-paths.sh
│   ├── test-adaptive-brightness.sh
│   ├── test-all.sh
│   ├── test-audio-amp-guard.sh
│   ├── test-audio-calibrate.sh
│   ├── test-bk.sh
│   ├── test-bt-mapper-ghost.sh
│   ├── test-bt-mapper-robust.sh
│   ├── test-bt-mapper-user.sh
│   ├── test-daemon.sh
│   ├── test-diagnose-klog.sh
│   ├── test-duo-backlight.sh
│   ├── test-fn-lock-bt.sh
│   ├── test-kb-backlight-bt.sh
│   ├── test-kb-backlight.sh
│   ├── test-mic-boost.sh
│   ├── test-nightlight-session.sh
│   ├── test-oled-protect.sh
│   ├── test-resume-audio.sh
│   ├── test-resume-display.sh
│   ├── test-setup-touch-x11.sh
│   ├── test-thermal-monitor.sh
│   ├── test-tlp-config.sh
│   ├── test-toggle-bluetooth.sh
│   ├── test-weekly-maintenance.sh
│   ├── test-zenbook-doctor.sh
│   ├── test-zenbook-health-check.sh
│   ├── test-zenbook-sudoers.sh
│   ├── test_hardware.sh
│   ├── thermal-monitor.sh
│   ├── thermal-stress-test.sh
│   ├── toggle-bluetooth.sh
│   ├── touch-remap.sh
│   ├── wayland-display-mgr.py
│   ├── webcam-diagnose.sh
│   ├── webcam-optimize.sh
│   ├── webcam-privacy.sh
│   ├── weekly-maintenance.sh
│   ├── wifi-diagnose.sh
│   ├── zenbook-boot-test.sh
│   ├── zenbook-config.sh
│   ├── zenbook-doctor.sh
│   ├── zenbook-health-check.sh
│   ├── zenbook-sudoers.sh
│   ├── zenbook-usb-net-on.sh
│   └── zzz-keyboard-light
├── systemd/
│   ├── battery-limit.service
│   ├── brightness-sync.service
│   ├── mic-boost.service
│   ├── zenbook-adaptive-brightness.service
│   ├── zenbook-audio-guard.service
│   ├── zenbook-auto-display.service
│   ├── zenbook-bt-keyboard.service
│   ├── zenbook-config.service
│   ├── zenbook-doctor.service
│   ├── zenbook-doctor.timer
│   ├── zenbook-duo.service
│   ├── zenbook-light-monitor.service
│   ├── zenbook-nightlight.service
│   ├── zenbook-presleep-light.service
│   ├── zenbook-resume-audio.service
│   ├── zenbook-resume-display.service
│   ├── zenbook-suspend-backlight.service
│   └── zenbook-thermal.service
├── .gitignore
├── .shellcheckrc
├── ACTION_PLAN.md
├── AGENTS.md
├── AUDIT_REPORT.md
├── INSTALL.md
├── LICENSE
├── README.md
├── SNAPSHOT_PRE_APAGADO.txt
├── SPEC.md
├── STRUCTURE.md
└── USAGE.md
```

## Qué queda fuera del árbol y por qué

- `.git/`, `.video_agent/`: no son parte del proyecto.
- `daemon/src/*.o`, `daemon/zenbook-duo`, `daemon/zenbook-sendkey`: productos de
  `make -C daemon` (los crea `deploy.sh`; no se versionan).
- `systemd/zenbook-resume-audio.service`: retirado en la ronda 11; se conserva para
  rollback y **no** se instala.

## Los bancos de pruebas (`scripts/test-*.sh`)

Son herméticos: simulan sysfs, systemd, Bluetooth y PipeWire con dobles, se ejecutan
como usuario normal y no tocan el hardware. `scripts/test-all.sh` los pasa todos
juntos y sale con error si uno falla.
