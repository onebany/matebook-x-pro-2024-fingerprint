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

echo "services"
for s in open-fprintd sil6250d; do
    systemctl is-active -q "$s" && ok "$s active" || fail "$s not active (journalctl -u $s -b)"
done
systemctl is-enabled fprintd.service 2>/dev/null | grep -q masked && ok "stock fprintd masked" || fail "stock fprintd not masked"

echo "fprintd API"
if out="$(fprintd-list "$USER" 2>&1)"; then
    ok "device visible: $(grep -c '^ - ' <<<"$out") enrolled finger(s) for $USER"
else
    fail "fprintd-list: $out"
fi

echo "PAM"
grep -q pam_fprintd /etc/pam.d/common-auth \
    && fail "pam_fprintd in common-auth: password prompts will wait for the reader (sudo pam-auth-update --disable fprintd)" \
    || ok "common-auth clean (fingerprint via gdm-fingerprint only)"
grep -q pam_fprintd /etc/pam.d/gdm-fingerprint 2>/dev/null && ok "gdm-fingerprint present" || fail "gdm-fingerprint missing"

echo "last sil6250d messages"
journalctl -u sil6250d -n 5 --no-pager -o cat 2>/dev/null | sed 's/^/  /'

exit $rc
