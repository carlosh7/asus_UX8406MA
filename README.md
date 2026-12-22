# ASUS Zenbook Duo 2024 (UX8406MA) — Linux Hardware Support

[![License](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-Linux-4EA94B.svg)](https://www.linux.org/)
[![Distro](https://img.shields.io/badge/Ubuntu-24.04%2B-E95420.svg)](#supported-distributions)
[![Arch](https://img.shields.io/badge/Arch-Linux-1793D1.svg)](#supported-distributions)

**Everything the ASUS Zenbook Duo 2024 (UX8406MA) needs to work properly on Linux, installed with one command:** both screens, touch, the detachable Bluetooth keyboard and its backlight, screen brightness, fans, speakers, microphone and battery. Built and tested on Ubuntu with GNOME (Wayland); the installer also carries the package lists for Debian and Arch.

> **¿Hablas español?** La [guía de instalación paso a paso](docs/INSTALL.md), el [uso diario](USAGE.md) y la [resolución de problemas](docs/TROUBLESHOOTING.md) están en español.

---

## 🔍 Is this for my laptop?

Run this and compare:

```bash
cat /sys/class/dmi/id/product_name     # prints "ASUS Zenbook Duo UX8406MA_UX8406MA" (use sudo if you get "Permission denied")
```

| Model | Status |
|-------|--------|
| **UX8406MA** — Zenbook Duo (2024), Intel Core Ultra H series (Meteor Lake) | ✅ Supported. Tested on the Core Ultra 9 185H |
| **UX8406CA** — Zenbook Duo (2025), Intel Core Ultra 200H series | ❓ A different machine. Not tested |

---

## ✨ What You Get

| Feature | What it does |
|---------|--------------|
| 🖥️ **Dual Screen Management** | The bottom display switches on when the keyboard is detached and off when it is attached — or drive it yourself with `duo` |
| 👆 **Touch Mapping** | Both screens respond to touch and stylus in the right place |
| ⌨️ **Detachable Keyboard** | Works attached (USB) and detached (Bluetooth): media keys, Fn-lock and the backlight |
| ⌨️ **Keyboard Backlight** | Follows ambient light and your activity: off when you walk away, back on when you return |
| 🌗 **Adaptive Brightness** | Screen brightness follows ambient light; both panels stay in sync; your manual setting is kept |
| 🌡️ **Fans & Power** | `quiet` / `balanced` / `performance` chosen from the 15-second average CPU temperature (no fan flip-flop); the CPU rests when idle |
| 🔋 **Battery Protection** | Charge limit (default 80 %) |
| 🔊 **Audio** | Four speakers with a guard that brings them back after suspend, plus a microphone boost |
| 🌙 **Night Light & OLED Care** | GNOME night light for your session; screen blanking when idle |
| 🩺 **Self-Checking** | A doctor service every 15 minutes repairs what it can; services re-find their sensors after kernel updates; `zenbook-health-check.sh` verifies everything |

> No SSH, firewall, Docker or AI stack is installed. The Intel NPU driver is optional (`--with-npu`).

---

## 🚀 Quick Install (single command)

```bash
git clone https://github.com/carlosh7/asus_UX8406MA.git && cd asus_UX8406MA && sudo ./install/install.sh
```

**Requirements:** Ubuntu 24.04 or newer (tested on 26.04), GNOME on Wayland or X11, kernel 6.8 or newer recommended, internet access and `sudo`.

The installer:

1. Installs the dependencies (TLP and powertop among them) and compiles the small C daemon `zenbook-duo`.
2. Copies the scripts to `/usr/local/bin` and installs the systemd units, the udev rules, a TLP drop-in (`/etc/tlp.d/01-zenbook.conf`) and one sudoers file (`/etc/sudoers.d/zenbook-duo`) so brightness and battery commands work without a password.
3. Registers the keyboard's F-keys in GNOME and applies the battery charge limit.
4. Starts every service and runs `zenbook-health-check.sh`, printing the result.

No username is hardcoded: the installer takes the user who ran `sudo`. From a root shell, tell it who the desktop user is:

```bash
sudo INSTALL_USER=alice ./install/install.sh
```

To remove everything: `sudo ./install/uninstall.sh`.

Then **reboot** and check again:

```bash
zenbook-health-check.sh    # as your user or with sudo; ends with "ALL CHECKS PASSED"
duo status                 # Displays and keyboard state
```

---

## ⌨️ Everyday Commands

| Command | What it does |
|---------|--------------|
| `duo status` · `duo status-full` | Which displays are on, and details |
| `duo top` · `duo bottom` · `duo both` · `duo toggle` | Drive the displays yourself |
| `duo bat-limit 80` | Battery charge limit |
| `bk.py 0` … `bk.py 3` | Keyboard backlight: off, low, mid, high |
| `fn-lock.py 0` / `fn-lock.py 1` | Swap between media keys and F1–F12 (same as `Super`+`Esc`) |
| `zenbook-health-check.sh` | Full check of every piece |
| `zenbook-doctor.sh` | Repairs the common cases (run it with `sudo`) |
| `journalctl -u zenbook-duo -f` | Live log of the daemon |

The full `duo` reference is in [USAGE.md](USAGE.md).

---

## 🖥️ Supported Hardware

Reference unit — the machine everything is tested on:

| Component | Detail |
|-----------|--------|
| **Model** | ASUS Zenbook Duo 2024 (UX8406MA) |
| **CPU** | Intel Core Ultra 9 185H (16 cores / 22 threads) |
| **RAM** | 32 GB LPDDR5x |
| **Displays** | Dual 3K OLED, 2880×1800 @ 120 Hz |
| **Touch** | Dual ELAN controllers |
| **Audio** | Realtek ALC294 + CS35L41 smart amplifiers |
| **WiFi / Bluetooth** | Intel (Meteor Lake CNVi), AX211 |
| **Keyboard** | Detachable, USB + Bluetooth |

The component/driver matrix is in [SPEC.md](SPEC.md).

---

## 🗺️ Supported Distributions

| Distro | Status |
|--------|--------|
| Ubuntu 24.04+ | ✅ Tested every day (26.04, GNOME Wayland, kernel 7.0) |
| Debian 12+ | The installer has its package list; day-to-day testing is on Ubuntu |
| Arch Linux / Manjaro / EndeavourOS | Same |
| Pop!_OS / Linux Mint | Should work (same packages as Ubuntu) |

**GNOME on Wayland is the best-supported desktop.** X11 works for most features.

---

## 📦 What Gets Installed

**Systemd services** (enabled and started by the installer):

| Service | Purpose |
|---------|---------|
| `zenbook-duo` | C daemon: detects the keyboard (USB or Bluetooth) and switches the displays |
| `zenbook-thermal` | Chooses `quiet` / `balanced` / `performance` from the average CPU temperature |
| `zenbook-light-monitor` | Keyboard backlight (ambient light + idle-off) |
| `zenbook-adaptive-brightness` · `brightness-sync` | Screen brightness follows ambient light; both panels in sync |
| `zenbook-nightlight` | GNOME night light |
| `zenbook-audio-guard` | Keeps the smart amplifiers alive across suspend and resume |
| `zenbook-bt-keyboard` | Translates the keyboard's extra keys |
| `battery-limit` · `mic-boost` | 80 % charge limit · microphone gain |
| `zenbook-doctor.timer` | Every 15 minutes: re-checks and repairs what it can |
| `zenbook-suspend-backlight` · `zenbook-presleep-light` · `zenbook-resume-display` | Suspend and resume hooks |

`zenbook-auto-display` and `zenbook-resume-audio` are installed but left **disabled on purpose**: the daemon and the audio guard replace them.

Configuration lives in `/etc/zenbook-duo/`, state in `/var/lib/zenbook-duo/` and logs in `/var/log/zenbook-*.log`.

**Diagnostics:** `zenbook-health-check.sh`, `zenbook-doctor.sh`, `system-health.sh`, `ssd-health.sh`, `audio-diagnose.sh`, `audio-calibrate.sh`, `wifi-diagnose.sh`, `webcam-diagnose.sh`, `test_hardware.sh`.

---

## ⚠️ Known Limitations

- **Only the UX8406MA has been tested**, and the fan thresholds were calibrated on the Core Ultra 9 185H.
- **Debian and Arch installs are not exercised day to day.** Reports are welcome.
- **The `Fn` key is handled by the firmware** and never reaches Linux. Swap media and function keys with `Super`+`Esc`. `F12` does nothing.
- **Speakers after suspend:** in rare cases they stay mute after resume. `zenbook-audio-guard` tries to bring them back; if it cannot, a full shutdown (not a reboot) fixes it.
- **Hibernation is not configured.** Suspend works.
- **Display flicker or a black panel on i915:** some kernel versions misbehave with Panel Self-Refresh on these two OLED panels. If you see it, try the kernel parameter `i915.enable_psr=0` — the experiment and its measurements are in [docs/GPU-EXPERIMENT-PSR.md](docs/GPU-EXPERIMENT-PSR.md).

---

## 📖 Documentation

| Doc | Content | Language |
|-----|---------|----------|
| [Beginner install guide](docs/INSTALL.md) | Step by step, from opening a terminal | Spanish |
| [Dependencies & manual steps](INSTALL.md) | Package lists per distro, what the installer does by hand | Spanish |
| [Usage & commands](USAGE.md) | Full `duo` command reference | Spanish |
| [Troubleshooting](docs/TROUBLESHOOTING.md) | Common issues, fixes and how to read each message | Spanish / English |
| [Hardware specs](SPEC.md) | Component and driver matrix, per-key status | English |
| [Hardware details](docs/HARDWARE.md) | What is inside and how it is wired | English |
| [System hardening & tuning](docs/SYSTEM-HARDENING.md) | Performance and battery tuning | English |
| [Audit report](AUDIT_REPORT.md) · [Action plan](ACTION_PLAN.md) | What was found, what was fixed, what is next | Spanish |

---

## 🆘 Getting Help

1. `zenbook-health-check.sh` tells you which piece is off.
2. `sudo zenbook-doctor.sh` repairs the common cases and says what it did.
3. [Troubleshooting](docs/TROUBLESHOOTING.md) explains each message you may see.
4. Still stuck? [Open an issue](https://github.com/carlosh7/asus_UX8406MA/issues/new) with the output of 1 and 2, plus `lsb_release -ds`, `uname -r`, `echo $XDG_SESSION_TYPE` and your `product_name`.

---

## 🛠️ For Contributors

```bash
./scripts/test-all.sh    # whole test suite, as a normal user, in about 2 minutes
```

The tests are hermetic (sysfs, systemd, Bluetooth and PipeWire are simulated) and never touch the hardware or need root. Every change comes with its test. Static checks: `shellcheck`, `ruff`, `bandit`.

Start with [AGENTS.md](AGENTS.md) (the rules of the repo), then [STRUCTURE.md](STRUCTURE.md) for the map of the files.

---

## 🤝 Credits

Based on work by:
- [alesya-h](https://github.com/alesya-h/zenbook-duo-2024-ux8406ma-linux) — Original display scripts
- [valirc](https://github.com/valirc/zenbook-duo-2024-ux8406ma-daemon) — C daemon
- [zakstam](https://github.com/zakstam/zenbook-duo-linux) — Rust implementation
- [fmstrat](https://github.com/fmstrat/zenbook-duo-linux) — Alternative approach

Not affiliated with ASUS. The installer changes system configuration (systemd units, udev rules, TLP, a sudoers file, modprobe options): use it at your own risk.

---

## 📄 License

MIT
