#!/usr/bin/env bash
#
# Huawei MateBook X Pro 2024 — Silead SIL6250 fingerprint reader (in the power
# button) on Ubuntu 26.04.
#
#   sudo ./install.sh
#
# What it does:
#   1. open-fprintd  (fprintd-compatible daemon that accepts out-of-tree backends)
#      replaces the stock fprintd D-Bus service via dpkg-divert, so apt upgrades
#      of fprintd do not undo it.
#   2. sil6250-linux (kernel module via DKMS + sil6250d Rust daemon).
#   3. PAM: fingerprint is used ONLY through GDM / GNOME lock screen, which run
#      the fingerprint and password prompts in parallel. It is removed from
#      common-auth, where it made every password prompt wait for the reader.
#
# Re-runnable. Pinned upstream commits are below.
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "run as root: sudo $0" >&2; exit 1; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${SRC:-/usr/local/src/matebook-fingerprint}"

OPENFPRINTD_REPO=https://github.com/uunicorn/open-fprintd.git
OPENFPRINTD_REF=b7073730bccca36e84484e3fcb4f8253ea038d07
SIL6250_REPO=https://github.com/AlexDaichendt/sil6250-linux.git
SIL6250_REF=0148954c0ee7559ae4d016aef64079d0c44474f3

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }

fetch() { # url ref dir
    if [[ -d "$3/.git" ]]; then
        git -C "$3" fetch -q origin
    else
        git clone -q "$1" "$3"
    fi
    git -C "$3" checkout -q "$2"
}

apply_once() { # dir patch
    if git -C "$1" apply --reverse --check "$2" 2>/dev/null; then
        return
    fi
    git -C "$1" apply "$2"
}

log "Packages"
apt-get install -y --no-install-recommends \
    git build-essential dkms "linux-headers-$(uname -r)" cargo rustc \
    python3-setuptools python3-dbus python3-gi \
    fprintd libpam-fprintd >/dev/null

mkdir -p "$SRC"
log "Sources -> $SRC"
fetch "$OPENFPRINTD_REPO" "$OPENFPRINTD_REF" "$SRC/open-fprintd"
fetch "$SIL6250_REPO" "$SIL6250_REF" "$SRC/sil6250-linux"

# ---------------------------------------------------------------- open-fprintd
log "open-fprintd"
for p in "$HERE"/patches/open-fprintd-*.patch; do
    apply_once "$SRC/open-fprintd" "$p"
done

# The stock fprintd owns the D-Bus activation file and bus policy for
# net.reactivated.Fprint. Divert them so dpkg keeps its hands off ours.
for f in /usr/share/dbus-1/system-services/net.reactivated.Fprint.service \
         /usr/share/dbus-1/system.d/net.reactivated.Fprint.conf; do
    dpkg-divert --package matebook-fingerprint --divert "$f.fprintd" --rename "$f" >/dev/null
done
systemctl mask -q fprintd.service

(cd "$SRC/open-fprintd" && python3 setup.py -q install --force --install-layout deb --prefix=/usr --root=/)
install -m644 "$HERE/system/net.reactivated.Fprint.service" /usr/share/dbus-1/system-services/
install -m644 "$HERE/system/open-fprintd.service" \
              "$HERE/system/open-fprintd-suspend.service" \
              "$HERE/system/open-fprintd-resume.service" /etc/systemd/system/
systemctl daemon-reload
systemctl reload dbus 2>/dev/null || true
systemctl enable -q open-fprintd open-fprintd-suspend open-fprintd-resume
systemctl restart open-fprintd

# --------------------------------------------------------------------- sil6250
log "sil6250 kernel module + sil6250d (upstream install.sh)"
# Upstream copies the module into /usr/src for DKMS, installs udev rule, builds
# the daemon with cargo, installs unit + D-Bus policy, enables and starts it.
# Its `dkms add` refuses an already registered version, so drop ours first.
sil_ver="$(sed -n 's/^PACKAGE_VERSION="\(.*\)"/\1/p' "$SRC/sil6250-linux/kernel/dkms.conf")"
dkms remove "sil6250/$sil_ver" --all >/dev/null 2>&1 || true
(cd "$SRC/sil6250-linux" && ./install.sh)

# ------------------------------------------------------------------------- PAM
log "PAM: fingerprint only via gdm-fingerprint (parallel with password)"
# --disable records the choice in /var/lib/pam/seen, so later libpam-* upgrades
# (which re-run pam-auth-update) keep it off. --remove is meant for package
# removal and leaves the profile "unseen".
pam-auth-update --disable fprintd
if grep -q pam_fprintd /etc/pam.d/common-auth; then
    echo "!! pam_fprintd still in /etc/pam.d/common-auth — remove that line by hand" >&2
fi
[[ -f /etc/pam.d/gdm-fingerprint ]] || echo "!! /etc/pam.d/gdm-fingerprint missing (libpam-fprintd?)" >&2

install -m755 "$HERE/scripts/fingerprint-diagnose.sh" /usr/local/bin/fingerprint-diagnose

cat <<EOF

Done. Enroll a finger (sensor is the POWER BUTTON, hold 2-3 s per step):

    fprintd-enroll

Then lock the screen: touch the button or type the password, whichever first.
Diagnostics: fingerprint-diagnose
EOF
