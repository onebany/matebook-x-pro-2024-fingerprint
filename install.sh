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

# A partial checkout must not silently drop a security or matcher patch.
sil_patches=("$HERE"/patches/sil6250-{capture,install,sift,verify}.patch)
manager_patches=("$HERE"/patches/open-fprintd-{glib,proxy-device-props,root-only-manager}.patch)
units=("$HERE"/system/open-fprintd{,-suspend,-resume}.service)
for f in "${sil_patches[@]}" "${manager_patches[@]}" "${units[@]}" \
         "$HERE/system/net.reactivated.Fprint.service" "$HERE/scripts/fingerprint-diagnose.sh"; do
    [[ -f $f && -s $f ]] || { echo "Incomplete checkout: missing or empty $f" >&2; exit 1; }
done
if ! grep -Eq '^[[:space:]]*auth[[:space:]]+[^#]*[[:space:]]pam_fprintd\.so([[:space:]]|$)' /etc/pam.d/gdm-fingerprint; then
    echo "Expected GDM's fingerprint auth profile in /etc/pam.d/gdm-fingerprint (gdm3)." >&2
    exit 1
fi

# Never apply a changed patch over a cached tree patched by an earlier release.
patchset=$(cat "${sil_patches[@]}" | sha256sum)
SIL_SRC="$SRC/sil6250-linux-${SIL6250_REF:0:8}-${patchset:0:8}"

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

sil_stage() {
    (cd "$SIL_SRC" && PREFIX=/usr/local SIL6250_WRAPPED=1 ./install.sh "$1")
}

# Only a confirmed stopped service (including first install) may skip backup.
# An error querying systemd is not evidence that there is no running backend.
backend_state() {
    local info state pid
    info=$(systemctl show -p ActiveState -p MainPID sil6250d) || return 1
    state=$(sed -n 's/^ActiveState=//p' <<<"$info")
    pid=$(sed -n 's/^MainPID=//p' <<<"$info")
    if [[ $pid == 0 && ( $state == inactive || $state == failed ) ]]; then
        echo stopped
    elif [[ $state == active && $pid =~ ^[1-9][0-9]*$ && /proc/$pid/exe -ef /usr/local/bin/sil6250d ]]; then
        echo running
    else
        echo "!! Uncertain sil6250d state or interrupted upgrade. Check the service and /run/sil6250-backup.* before retrying." >&2
        return 1
    fi
}

# Device numbering depends on registration order. The manager can also retain
# offline devices, so check a live call by name without claiming or scanning.
reader_responds() {
    local path name service=net.reactivated.Fprint
    local -a reply bus=(busctl --system --timeout=1s --auto-start=no)
    # busctl prints: ao COUNT "PATH" ...; D-Bus object paths contain no spaces.
    read -r -a reply < <("${bus[@]}" call "$service" /net/reactivated/Fprint/Manager \
        "$service.Manager" GetDevices) || return 1
    for path in "${reply[@]:2}"; do
        path=${path//\"/}
        name=$("${bus[@]}" get-property "$service" "$path" "$service.Device" name) || continue
        [[ $name == 's "sil6250"' ]] || continue
        "${bus[@]}" call "$service" "$path" "$service.Device" ListEnrolledFingers s .install-check && return 0
    done
    return 1
}

backend_ready() {
    local deadline=$((SECONDS + 8))
    while (( SECONDS < deadline )); do
        if systemctl is-active -q open-fprintd && reader_responds >/dev/null 2>&1 &&
           [[ $(backend_state 2>/dev/null) == running ]]; then
            return 0
        fi
        sleep 0.2
    done
    echo "!! Could not confirm sil6250d and its registration; check journalctl -b -u open-fprintd -u sil6250d" >&2
    return 1
}

# Serialize upgrades. Never back up an unconfirmed replacement as the live build.
exec 9>>/run/sil6250-upgrade.lock
flock -w 6 9 || { echo "Another SIL6250 upgrade is in progress." >&2; exit 1; }
backend_state >/dev/null

log "Packages"
apt-get install -y --no-install-recommends --no-remove \
    ca-certificates git build-essential dkms kmod "linux-headers-$(uname -r)" \
    cargo rustc libssl-dev pkg-config \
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

mkdir -p "$SRC"
log "Sources -> $SRC"
fetch "$OPENFPRINTD_REPO" "$OPENFPRINTD_REF" "$SRC/open-fprintd"
fetch "$SIL6250_REPO" "$SIL6250_REF" "$SIL_SRC"
for p in "${sil_patches[@]}"; do
    apply_once "$SIL_SRC" "$p"
done

# Fail on missing crates or incompatible build dependencies before switching
# the D-Bus service. Upstream reuses this build during installation.
log "Building sil6250d"
(cd "$SIL_SRC" && cargo build --locked --release -p sil6250d)

for p in "${manager_patches[@]}"; do
    apply_once "$SRC/open-fprintd" "$p"
done

# Fail on a missing module or unsafe device before replacing the D-Bus service.
sil_stage kernel
if [[ ! -c /dev/sil6250 || $(stat -c '%u:%g:%a' /dev/sil6250) != 0:0:600 ]]; then
    echo "!! Expected /dev/sil6250 character device owned by root:root with mode 0600" >&2
    exit 1
fi

# Back up only a running backend; never copy enrollment data.
backup=
state=$(backend_state)
if [[ $state == running ]]; then
    backup="$(mktemp -d /run/sil6250-backup.XXXXXXXX)"
    backend=(/usr/local/bin/sil6250d /etc/systemd/system/sil6250d.service
             /etc/dbus-1/system.d/io.github.uunicorn.Fprint.conf)
    cp -a "${backend[@]}" "$backup/"
fi

# ---------------------------------------------------------------- open-fprintd
log "open-fprintd"

# The stock fprintd owns the D-Bus activation file and bus policy for
# net.reactivated.Fprint. Divert them so dpkg keeps its hands off ours.
for f in /usr/share/dbus-1/system-services/net.reactivated.Fprint.service \
         /usr/share/dbus-1/system.d/net.reactivated.Fprint.conf; do
    dpkg-divert --package matebook-fingerprint --divert "$f.fprintd" --rename "$f" >/dev/null
done
systemctl mask --now -q fprintd.service

(cd "$SRC/open-fprintd" && python3 setup.py -q install --force --install-layout deb --prefix=/usr --root=/)
install -m644 "$HERE/system/net.reactivated.Fprint.service" /usr/share/dbus-1/system-services/
install -m644 "${units[@]}" /etc/systemd/system/
systemctl daemon-reload
systemctl reload dbus 2>/dev/null || true
systemctl enable -q open-fprintd open-fprintd-suspend open-fprintd-resume

systemctl restart open-fprintd

log "Installing sil6250d and checking D-Bus registration"
if ! sil_stage daemon || ! backend_ready; then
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

Done. Reboot when convenient to use the installed kernel module. Then run as your user:

    fingerprint-diagnose
    fprintd-list "$USER"

Test existing prints with fprintd-verify. To add a print, use fprintd-enroll -f NAME
only with an unused finger name. Reusing a name can replace a print.
EOF
