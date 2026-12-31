#!/usr/bin/env bash
# shellcheck disable=SC2015  # "test && ok || fail": ok() always succeeds, so this is a plain if/else
# Quick health check of the SIL6250 fingerprint stack.
set -u   # no pipefail: grep -q closing a pipe must not fail a check

ok()   { printf '  \033[32mOK\033[0m   %s\n' "$*"; }
fail() { printf '  \033[31mFAIL\033[0m %s\n' "$*"; rc=1; }
rc=0

echo "kernel"
lsmod | grep -q '^sil6250' && ok "sil6250 module loaded" || fail "sil6250 not loaded (sudo modprobe sil6250; dkms status)"
[[ -e /dev/sil6250 ]] && ok "/dev/sil6250 $(stat -c '%U:%G %a' /dev/sil6250)" || fail "/dev/sil6250 missing"

loaded=$(cat /sys/module/sil6250/srcversion 2>/dev/null)
installed=$(modinfo -F srcversion sil6250 2>/dev/null)
if [[ -n $loaded && -n $installed && $loaded != "$installed" ]]; then
    echo "  pending reboot: loaded $loaded, on disk $installed"
fi

echo "services"
for s in open-fprintd sil6250d; do
    systemctl is-active -q "$s" && ok "$s active" || fail "$s not active (journalctl -u $s -b)"
done
systemctl is-enabled fprintd.service 2>/dev/null | grep -q masked && ok "stock fprintd masked" || fail "stock fprintd not masked"

echo "fprintd API"
if out="$(LC_ALL=C timeout 8s fprintd-list "$USER" 2>&1)"; then
    ok "device visible: $(grep -c '^ - ' <<<"$out") enrolled finger(s) for $USER"
else
    fail "fprintd-list: $out"
fi

echo "PAM"
grep -q pam_fprintd /etc/pam.d/common-auth \
    && fail "pam_fprintd in common-auth: password prompts will wait for the reader (sudo pam-auth-update --disable fprintd)" \
    || ok "common-auth clean (fingerprint via gdm-fingerprint only)"
grep -q pam_fprintd /etc/pam.d/gdm-fingerprint 2>/dev/null && ok "gdm-fingerprint present" || fail "gdm-fingerprint missing"

echo "sil6250d (current boot, not a recognition rate)"
journalctl -q -b -u sil6250d --no-pager -o cat | awk '
    /verify error: cancelled/ { cancelled++; next }
    /verify error:|verify task panicked:/ { errors++ }
    END {
        if (NR) printf "  legacy cancellation warnings: %d; other verify errors: %d\n", cancelled, errors
        else print "  no journal entries visible"
    }'
echo "Test a touch with fprintd-verify (retry-scan = poor capture, no-match = mismatch)."

exit $rc
