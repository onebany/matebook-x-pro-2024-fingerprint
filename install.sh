#!/usr/bin/env bash
#
# Huawei MateBook X Pro 2024 — Silead SIL6250 fingerprint reader (in the power
# button) on Ubuntu.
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

compgen -G '/sys/bus/acpi/devices/SIL6250:*' >/dev/null || {
    echo "No SIL6250 ACPI device; leaving the fingerprint stack alone." >&2
    exit 1
}

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${SRC:-/usr/local/src/matebook-fingerprint}"

OPENFPRINTD_REPO=https://github.com/uunicorn/open-fprintd.git
OPENFPRINTD_REF=b7073730bccca36e84484e3fcb4f8253ea038d07
SIL6250_REPO=https://github.com/AlexDaichendt/sil6250-linux.git
# Keep the existing sensor connection; backport EC and resume fixes only.
SIL6250_REF=9b2ce0e38f1ead9233febb657f7f82a882b3bd0d
SIL_SRC="$SRC/sil6250-linux-${SIL6250_REF:0:8}"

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
apt-get install -y --no-install-recommends --no-remove \
    git build-essential dkms "linux-headers-$(uname -r)" cargo rustc libssl-dev pkg-config \
    python3-setuptools python3-dbus python3-gi \
    fprintd libpam-fprintd >/dev/null

# ------------------------------------------------------------------------- PAM
log "PAM: fingerprint only via gdm-fingerprint (parallel with password)"
# --disable records the choice in /var/lib/pam/seen, so later libpam-* upgrades
# (which re-run pam-auth-update) keep it off. --remove is meant for package
# removal and leaves the profile "unseen".
pam-auth-update --disable fprintd
if [[ ! -r /etc/pam.d/common-auth ]] || grep -q pam_fprintd /etc/pam.d/common-auth; then
    echo "!! cannot verify a clean /etc/pam.d/common-auth; check the local PAM configuration" >&2
    exit 1
fi
[[ -f /etc/pam.d/gdm-fingerprint ]] || echo "!! /etc/pam.d/gdm-fingerprint missing (libpam-fprintd?)" >&2

mkdir -p "$SRC"
log "Sources -> $SRC"
fetch "$OPENFPRINTD_REPO" "$OPENFPRINTD_REF" "$SRC/open-fprintd"
fetch "$SIL6250_REPO" "$SIL6250_REF" "$SIL_SRC"
for p in "$HERE"/patches/sil6250-*.patch; do
    apply_once "$SIL_SRC" "$p"
done

# Fail on missing crates or incompatible build dependencies before switching
# the D-Bus service. Upstream reuses this build during installation.
log "Building sil6250d"
(cd "$SIL_SRC" && cargo build --locked --release -p sil6250d)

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

# Back up only a running backend; never copy enrollment data.
backup=
if systemctl is-active -q sil6250d; then
    backup="$(mktemp -d /run/sil6250-backup.XXXXXXXX)"
    backend=(/usr/local/bin/sil6250d /etc/systemd/system/sil6250d.service
             /etc/dbus-1/system.d/io.github.uunicorn.Fprint.conf)
    cp -a "${backend[@]}" "$backup/"
fi
systemctl restart open-fprintd

log "sil6250 kernel module + sil6250d (upstream install.sh)"
if ! (cd "$SIL_SRC" && PREFIX=/usr/local ./install.sh); then
    if [[ -n $backup ]]; then
        echo "!! SIL6250 upgrade failed; restoring backend from $backup" >&2
        for f in "${backend[@]}"; do
            cp -aT --remove-destination "$backup/${f##*/}" "$f"
        done
        systemctl daemon-reload
        systemctl reload dbus 2>/dev/null || true
        systemctl restart sil6250d
    fi
    exit 1
fi
if [[ -n $backup ]]; then rm -rf -- "$backup"; fi

install -m755 "$HERE/scripts/fingerprint-diagnose.sh" /usr/local/bin/fingerprint-diagnose

cat <<'EOF'

Done. Reboot to load the new kernel module. Test existing prints first:

    fprintd-verify

Before adding a finger, check existing names: fprintd-list "$USER"
Use fprintd-enroll -f NAME only with an unused finger to avoid replacing a print.

Then lock the screen: touch the button or type the password, whichever first.
Diagnostics: fingerprint-diagnose
EOF
