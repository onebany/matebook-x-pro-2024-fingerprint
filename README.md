# Huawei MateBook X Pro 2024 — fingerprint (SIL6250) on Ubuntu

Silead SIL6250 reader in the power button. Login and lock screen accept
**finger or password, whichever comes first** (GDM/GNOME run both prompts in
parallel). `sudo` and polkit dialogs use the password only.

For **ACPI SIL6250** only (EC mailbox, not Goodix SPI). Keep a working
password. The installer changes system authentication services. This revision
pins `sil6250-linux` at `9b2ce0e` (access and parser fixes, before automatic
key provisioning). It keeps the existing connection method, does not write a
new sensor key, and does not migrate or delete enrollment files. Windows Hello
has not been tested. This build assumes the reader already works with that
connection method.

Install from this checkout, then reboot to pick up the new DKMS module:

```bash
sudo ./install.sh
```

After reboot run `fingerprint-diagnose`. Test existing prints first with
`fprintd-verify`. To add a finger, run `fprintd-list "$USER"` first and choose
an **unused** finger with `fprintd-enroll -f NAME`. Reusing a name can replace
its template. Lift fully and vary placement between the 15 accepted touches.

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
The SIL6250 source directory includes the short revision to keep builds separate.
The patches adapt the suspend/reopen, IRQ readiness and polling fixes from
upstream #16 and #19 (`05aa12d`, `95ca7aa`, `17a1c36`, `7958e91`). They do not
include the provisioning or diagnostic tools, or the extra capture at cold boot.

## What install.sh changes

| Step | Detail |
|------|--------|
| open-fprintd | Installed system-wide. Stock `fprintd` D-Bus activation and bus policy are diverted with `dpkg-divert`, `fprintd.service` is masked, so apt upgrades cannot switch the stack back. |
| open-fprintd patches | Device properties (`num-enroll-stages`, `scan-type`) are read from the backend instead of hardcoded, so GNOME Settings shows correct enrollment progress (15 stages). `RegisterDevice`/`Suspend`/`Resume` accept only root callers: upstream lets any local user re-point the device to a fake backend that always reports a match. |
| suspend/resume | `open-fprintd-suspend/resume.service` notify the backend around sleep. |
| sil6250 | Versioned DKMS module, root-only `/dev/sil6250` rule, Rust daemon and systemd sandbox. Replaces only the running kernel’s on-disk module, not all DKMS builds. |
| PAM | `pam-auth-update --disable fprintd`. Fingerprint stays in `/etc/pam.d/gdm-fingerprint`. |

An upgrade saves the running backend’s binary, service and bus policy before
switching. If the SIL6250 install fails, it attempts to restore those files and
restart the previous backend. This is **not** a full system rollback: it does not
undo packages, DKMS, udev, open-fprintd, PAM or changes on the sensor.

## Verification and troubleshooting

- Stopping verification (e.g. after entering a password) must not publish a
  result. `verify-retry-scan` requests another touch, `verify-no-match` means
  a comparison failed, `verify-unknown-error` indicates a backend failure.
  A comparison that predates a detected sleep is discarded before publication.
  A missing or empty record in the gallery is an error, not a partial match.
  An idle poll keeps waiting. A transport timeout is an error, not a mismatch.
- Compare independent touches before and after suspend with `fprintd-verify`.
  Or, as the logged-in user, run `./scripts/fingerprint-trial.py` for 10 manual
  attempts per session. Press Enter, then touch once with an enrolled finger.
  The script stops each request on its **first** response (including a retry),
  or after 20 s. A timeout, cancellation or device error is not a mismatch.
  Do not share images, templates or transport traces. No threshold was lowered.
- Both paths reject poor scans and frames with too few features to match.
  Enrollment also rejects near-duplicates. Older
  templates in `/var/lib/open-fprintd/sil6250/` are not automatically improved.
- `#![forbid(unsafe_code)]` applies to `sil6250d`, **not** the hardware
  library, dependencies or kernel module. The daemon is built with `--locked`.

Offline tests in a **patched** SIL6250 source checkout with cached dependencies
(no device or system bus required; run as a regular user):

```bash
cargo test --locked --offline -p sil6250 --lib
cargo test --locked --offline -p sil6250d
dbus-run-session -- cargo test --locked --offline -p sil6250d -- --ignored
```

## Requirements

Ubuntu with GDM/GNOME, DKMS-capable kernel, Rust toolchain, pkg-config and
OpenSSL headers. Originally installed on 26.04; this revision has been build
tested on Ubuntu 26.10, not yet validated with live fingerprint authentication.

## License

GPL-2.0-or-later. Upstream code is fetched at install time;
patches modify open-fprintd and sil6250-linux under their respective licenses.
