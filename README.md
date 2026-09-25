# Huawei MateBook X Pro 2024 — fingerprint (SIL6250) on Ubuntu

Silead SIL6250 reader in the power button. Login and lock screen accept
**finger or password, whichever comes first** (GDM/GNOME run both prompts in
parallel). `sudo` and polkit dialogs use the password only.

Install (one command), then enroll a finger:

```bash
sudo apt install -y git && git clone https://github.com/onebany/matebook-x-pro-2024-fingerprint && sudo ./matebook-x-pro-2024-fingerprint/install.sh
fprintd-enroll          # hold a finger on the POWER BUTTON 2-3 s per step
```

All three MateBook X Pro 2024 repos ([camera](https://github.com/onebany/matebook-x-pro-2024-camera),
[fingerprint](https://github.com/onebany/matebook-x-pro-2024-fingerprint),
[audio-power](https://github.com/onebany/matebook-x-pro-2024-audio-power)) at once, then reboot:

```bash
sudo apt install -y git && for r in camera fingerprint audio-power; do git clone https://github.com/onebany/matebook-x-pro-2024-$r && sudo ./matebook-x-pro-2024-$r/install.sh || break; done
```

Built on:

- [AlexDaichendt/sil6250-linux](https://github.com/AlexDaichendt/sil6250-linux) — kernel module + `sil6250d`
- [uunicorn/open-fprintd](https://github.com/uunicorn/open-fprintd) — fprintd-compatible daemon

Both are cloned at pinned commits into `/usr/local/src/matebook-fingerprint`.

## What install.sh changes

| Step | Detail |
|------|--------|
| open-fprintd | Installed system-wide. Stock `fprintd` D-Bus activation and bus policy are diverted with `dpkg-divert`, `fprintd.service` is masked, so apt upgrades cannot switch the stack back. |
| open-fprintd patches | Device properties (`num-enroll-stages`, `scan-type`) are read from the backend instead of hardcoded, so GNOME Settings shows correct enrollment progress (15 stages). `RegisterDevice`/`Suspend`/`Resume` accept only root callers: upstream lets any local user re-point the device to a fake backend that always reports a match. |
| suspend/resume | `open-fprintd-suspend/resume.service` notify the backend around sleep. |
| sil6250 | Upstream `install.sh`: DKMS module, udev rule (`/dev/sil6250`), Rust daemon, unit, D-Bus policy. No debug logging. |
| PAM | `pam-auth-update --disable fprintd`. Fingerprint stays in `/etc/pam.d/gdm-fingerprint`. |

## Notes

- The finger must have been enrolled in Windows once on this laptop; the sensor's
  TLS keys are provisioned there.
- Diagnostics: `fingerprint-diagnose`.
- Templates live in `/var/lib/open-fprintd/sil6250/`.
- If crates.io is unreachable, put a mirror in `/root/.cargo/config.toml` before
  running `install.sh` (the daemon is built as root).

## Requirements

Ubuntu 26.04 with GDM/GNOME (parallel fingerprint prompt), DKMS-capable kernel,
Rust toolchain from the archive (`cargo`, `rustc`).

## License

GPL-2.0-or-later. Upstream code is fetched at install time;
`patches/open-fprintd-*.patch` modify open-fprintd (GPL-2.0).
