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

## Install

Use Ubuntu Desktop with GDM/GNOME, systemd, and a kernel with matching
headers available through APT. You need access to this GitLab project, the
Ubuntu repositories, GitHub and crates.io. With Secure Boot, the kernel
must trust the DKMS signing key before the module can load.

From a **complete, up-to-date checkout** of `main`, the only installer is:

```bash
sudo ./install.sh
```

Starting without a checkout? Install Git if needed (`sudo apt install git`),
then run this as your regular user with GitLab access:

```bash
git clone --branch main --single-branch https://git.net.bany.one/bany/matebook-x-pro-2024-fingerprint.git &&
  cd matebook-x-pro-2024-fingerprint &&
  sudo ./install.sh
```

Keep `patches/`, `system/` and `scripts/` next to `install.sh`. The script
installs the build dependencies (including Rust), fetches the pinned sources,
applies all seven patches, builds the DKMS module and `sil6250d`, and configures
open-fprintd, PAM and the services. **No separate build, patch or speed-up
installer is needed.** It checks the device permissions and the backend's
response through open-fprintd by device name. It does not scan a finger or
reboot the laptop.

## After installation

Reboot when convenient to load the installed module. An upgrade can leave the
previous module running until then. As your regular user, run:

```bash
fingerprint-diagnose
fprintd-list "$USER"
```

- If prints are listed, test them first with `fprintd-verify`. No need to
  enroll them again.
- To add a print, run `fprintd-enroll -f NAME`, replacing `NAME` with an
  **unused** finger name. Reusing a name can replace its template. Lift fully
  and vary placement between the 15 accepted touches, then run `fprintd-verify`.

## Sources and patches

Built on:

- [AlexDaichendt/sil6250-linux](https://github.com/AlexDaichendt/sil6250-linux) — kernel module + `sil6250d`
- [uunicorn/open-fprintd](https://github.com/uunicorn/open-fprintd) — fprintd-compatible daemon

Both are cloned at pinned commits into `/usr/local/src/matebook-fingerprint`.
The SIL6250 directory name includes the source revision and a digest of its
patches, so an older patched tree is not reused after a patch changes.
The patches adapt the suspend/reopen, IRQ readiness and polling fixes from
upstream #16 and #19 (`05aa12d`, `95ca7aa`, `17a1c36`, `7958e91`). They do not
include the provisioning or diagnostic tools, or the extra capture at cold boot.
`sil6250-sift.patch` computes each descriptor distance once in batches for
both match directions. It does not change the thresholds or skip any prints.

## What install.sh changes

| Step | Detail |
|------|--------|
| open-fprintd | Installed system-wide. Stock `fprintd` D-Bus activation and bus policy are diverted with `dpkg-divert`. `fprintd.service` is stopped and masked. |
| open-fprintd patches | Device properties (`num-enroll-stages`, `scan-type`) are read from the backend instead of hardcoded, so GNOME Settings shows correct enrollment progress (15 stages). `RegisterDevice`/`Suspend`/`Resume` accept only root callers: upstream lets any local user re-point the device to a fake backend that always reports a match. |
| suspend/resume | `open-fprintd-suspend/resume.service` notify the backend around sleep. |
| sil6250 | Versioned DKMS module, root-only `/dev/sil6250` rule, Rust daemon and systemd sandbox. Replaces only the running kernel’s on-disk module, not all DKMS builds. |
| PAM | `pam-auth-update --disable fprintd`. Fingerprint stays in `/etc/pam.d/gdm-fingerprint`. |

If the module cannot load or `/dev/sil6250` is not a root-only character
device, installation stops before switching the D-Bus service. Check
`dkms status` and the module signing instructions for your Ubuntu release.
After fixing the cause, rerun `sudo ./install.sh` from this checkout.

An upgrade saves the running backend’s binary, service and bus policy before
switching. If the daemon install or final D-Bus check fails, it attempts to
restore those files and restart the previous backend. This is **not** a full
system rollback: it does not undo packages, DKMS, udev, open-fprintd, PAM or
changes on the sensor.

If a switch is interrupted and the running `sil6250d` differs from the file
on disk, the installer refuses to use that file as a backup. Check the service
and any `/run/sil6250-backup.*` directory **before restarting or rebooting**.
These temporary backups do not survive reboot.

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

### Optional developer tests

These are **not installation steps**. Run in a writable, patched `sil6250-linux`
source tree with cached dependencies, not in this wrapper repository
(no device or system bus required; run as a regular user):

```bash
cargo test --locked --offline -p sil6250 --lib
cargo test --locked --offline -p sil6250d
dbus-run-session -- cargo test --locked --offline -p sil6250d -- --ignored
```

## Test scope

The stack has been used on a MateBook X Pro 2024 with Ubuntu 26.10. The
one-script installation and repeat runs were tested in isolation with real
Rust and DKMS builds and a private D-Bus. Package installation, systemd,
udev and hardware were simulated. This is not a fresh-OS login test.

## License

GPL-2.0-or-later. Upstream code is fetched at install time;
patches modify open-fprintd and sil6250-linux under their respective licenses.
