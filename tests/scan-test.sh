#!/usr/bin/env bash
# Tests the decisions in scan-image/scan.sh with stubbed scanners. Needs only bash.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/syft" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$CALLS"
for a in "$@"; do case "$a" in *-json=*) echo '{}' > "${a#*=}" ;; esac; done
STUB
# The gate call (--fail-on) exits with GATE_CODE, or with FIXED_CODE for --only-fixed.
cat > "$tmp/grype" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$CALLS"
for a in "$@"; do case "$a" in table=*) echo "node 1.0 CVE-1 Critical" > "${a#*=}" ;; json=*) echo '{"matches":[]}' > "${a#*=}" ;; esac; done
case "$*" in
  *--only-fixed*) exit "${FIXED_CODE:-0}" ;;
  *--fail-on*) exit "${GATE_CODE:-0}" ;;
esac
exit "${REPORT_CODE:-0}"
STUB
chmod +x "$tmp/syft" "$tmp/grype"

failures=0
# check <name> <want exit> <want blocked> <env...>
check() {
  local name="$1" want="$2" blocked="$3" code=0 got
  shift 3
  rm -rf "$tmp/out" "$tmp/calls" "$tmp/output" "$tmp/summary"
  touch "$tmp/output" "$tmp/calls" "$tmp/summary"
  env IMAGE=oci-archive:x.tar SYFT="$tmp/syft" GRYPE="$tmp/grype" OUT_DIR="$tmp/out" CALLS="$tmp/calls" \
    GITHUB_OUTPUT="$tmp/output" GITHUB_STEP_SUMMARY="$tmp/summary" "$@" \
    bash scan-image/scan.sh > "$tmp/log" 2>&1 || code=$?
  got="$(sed -n 's/^blocked=//p' "$tmp/output")"
  if [ "$code" = "$want" ] && [ "$got" = "$blocked" ]; then
    echo "ok: $name"
  else
    echo "FAIL: $name (exit $code, want $want; blocked '$got', want '$blocked')"
    cat "$tmp/log"
    failures=1
  fi
}
has() { grep -q -e "$2" "$tmp/$1" || { echo "FAIL: no '$2' in $1"; failures=1; }; }

check "clean image passes" 0 false
check "fixable finding blocks" 1 true FIXED_CODE=2
has summary "CVE-1"
check "unfixed finding passes but is reported" 0 false GATE_CODE=2
has summary "CVE-1"
check "unfixed finding blocks when only-fixed is off" 1 true GATE_CODE=2 ONLY_FIXED=false
check "a broken gate scan fails, not as a finding" 1 "" FIXED_CODE=1
check "a broken report scan fails, not as a finding" 1 "" REPORT_CODE=1
check "every platform is scanned" 1 true FIXED_CODE=2 "PLATFORMS=linux/amd64, linux/arm64"
has calls "--platform linux/amd64"
has calls "--platform linux/arm64"
has log "linux/amd64 linux/arm64"
check "a bad cutoff is refused" 1 "" CUTOFF=severe
check "a bad only-fixed is refused" 1 "" ONLY_FIXED=yes
exit "$failures"
