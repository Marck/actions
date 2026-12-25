#!/usr/bin/env bash
# Tests the decisions in check-image/check.sh with a stubbed gh. Needs bash and jq.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" "$tmp/reports"

cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$CALLS"
case "$1 $2" in
  "issue list") [ "${ISSUES:-}" != off ] || exit 1; echo "${ISSUES:-[]}" ;;
  "run list") printf '%b' "${EARLIER:-}" ;;
esac
STUB
chmod +x "$tmp/bin/gh"

# finding <type> <name> <severity> <fix state> [fix date]
finding() {
  jq -nc --arg t "$1" --arg n "$2" --arg s "$3" --arg f "$4" --arg d "${5:-2020-01-01}" \
    '{vulnerability: {id: "CVE-1", severity: $s, fix: {state: $f, versions: ["2.0"], available: [{version: "2.0", date: $d}]}}, artifact: {type: $t, name: $n, version: "1.0"}}'
}
deb="$(finding deb libc6 High fixed)"
new="$(finding deb libssl High fixed "$(jq -rn 'now | strftime("%Y-%m-%d")')")"
npm="$(finding npm tar Critical fixed)"
low="$(finding deb small Medium fixed)"
unfixed="$(finding deb old Critical not-fixed)"
mine='[{"number": 7, "title": "Vulnerabilities with a fix in ghcr.io/o/app:latest", "author": {"is_bot": true}}]'
theirs='[{"number": 8, "title": "Vulnerabilities with a fix in ghcr.io/o/app:latest", "author": {"is_bot": false}}]'

failures=0
fail() { echo "FAIL: $name: $1"; cat "$tmp/calls" "$tmp/log"; failures=1; }
# check <name> <want exit> <findings> <env...>
check() {
  name="$1"
  local want="$2" matches="$3" code=0
  shift 3
  : > "$tmp/calls"
  : > "$tmp/summary"
  # Two platforms with the same findings: they have to be reported once.
  for p in amd64 arm64; do jq -s '{matches: .}' <<< "$matches" > "$tmp/reports/linux-$p.grype.json"; done
  env PATH="$tmp/bin:$PATH" CALLS="$tmp/calls" IMAGE=ghcr.io/o/app:latest CUTOFF=high REPORTS="$tmp/reports" \
    BRANCH=main ASSIGNEE=o GITHUB_REPOSITORY=o/app GITHUB_STEP_SUMMARY="$tmp/summary" BLOCKED=true "$@" \
    bash check-image/check.sh > "$tmp/log" 2>&1 || code=$?
  if [ "$code" = "$want" ]; then echo "ok: $name"; else fail "exit $code, want $want"; fi
}
did() { grep -q -e "$1" "$tmp/calls" || fail "did not call '$1'"; }
didnt() { ! grep -q -e "$1" "$tmp/calls" || fail "called '$1'"; }

check "nothing found, no issue" 0 "$low$unfixed" BLOCKED=false REBUILD_WORKFLOW=build.yml
didnt "workflow run"; didnt "issue create"; didnt "issue close"
check "solved closes the issue" 0 "" BLOCKED=false "ISSUES=$mine"
did "issue close 7"
check "system packages start a rebuild without an issue" 0 "$deb" REBUILD_WORKFLOW=build.yml
did "workflow run build.yml --ref main -f no-cache=true"; didnt "issue create"
check "a rebuild that did not help is reported" 0 "$deb" REBUILD_WORKFLOW=build.yml "EARLIER=https://x/1\tsuccess"
did "workflow run"; did "issue create"; did "previous rebuild.(https://x/1)"
check "a fix newer than the last rebuild is not reported" 0 "$new" REBUILD_WORKFLOW=build.yml "EARLIER=https://x/1\tsuccess"
did "workflow run"; didnt "issue create"
check "a failed rebuild is reported" 0 "$new" REBUILD_WORKFLOW=build.yml "EARLIER=https://x/1\tfailure"
did "workflow run"; did "issue create"
check "without a rebuild workflow it only reports" 0 "$deb"
didnt "workflow run"; did "issue create"; did "assignee o"; did "libc6"
check "other packages are reported, not rebuilt" 0 "$npm" REBUILD_WORKFLOW=build.yml
didnt "workflow run"; did "issue create"; did "tar"
check "both: a rebuild, and only the rest reported" 0 "$deb$npm$low$unfixed" REBUILD_WORKFLOW=build.yml
did "workflow run"; did "tar"; didnt "libc6"; didnt "small"; didnt "| .old. |"
[ "$(grep -c '| critical | npm |' "$tmp/calls")" = 1 ] || fail "a package is listed more than once"
check "an open issue is updated" 0 "$npm" "ISSUES=$mine"
did "issue edit 7"; didnt "issue create"
check "an issue from someone else is left alone" 0 "$npm" "ISSUES=$theirs"
didnt "issue edit"; did "issue create"

# Two dashboards: the oldest was left behind. Someone else's issue never counts.
dash="$(jq -nc --arg new "$(cat <<'EOF'
 - [ ] <!-- unpend-branch=renovate/app-1.x -->Update `app` to v1.2
 - [x] <!-- unschedule-branch=renovate/ticked -->Update ticked
 - [ ] <!-- unpend-branch=renovate/risky -->Update risky
 - [ ] <!-- rebase-branch=renovate/open -->Update open
 - [ ] <!-- create-all-awaiting-schedule-prs -->All at once
- [ ] <!-- manual job -->Run again
EOF
)" '[
  {number: 3, title: "Old", author: {is_bot: true, login: "app/renovate"}, body: " - [ ] <!-- unpend-branch=renovate/stale -->Update stale"},
  {number: 5, title: "New", author: {is_bot: true, login: "app/renovate"}, body: $new},
  {number: 9, title: "Fake", author: {is_bot: false, login: "someone"}, body: " - [ ] <!-- unpend-branch=renovate/fake -->Update fake"}]')"
none="$(jq -c '[.[1] | .body = "- [ ] <!-- manual job -->Run again"]' <<< "$dash")"
check "updates Renovate holds back get a box" 0 "$npm" "ISSUES=$dash" RUN_RENOVATE=true RENOVATE_SKIP=renovate/risky
did "^- \[ \] <!-- run-renovate=unpend-branch=renovate/app-1.x -->Update .app. to v1.2$"
did "^- \[ \] <!-- run-renovate=unschedule-branch=renovate/ticked -->"; did "^- \[ \] <!-- run-renovate=manual job -->"
did "^- Update risky (only from the dashboard, #5)"
didnt "stale"; didnt "fake"; didnt "Update open"; didnt "All at once"
check "nothing held back leaves only the search box" 0 "$npm" "ISSUES=$none" RUN_RENOVATE=true
did "not holding back any update"; did "run-renovate=manual job"; didnt "-branch="
check "no boxes without a dashboard" 0 "$npm" RUN_RENOVATE=true
did "issue create"; didnt "Renovate"
check "no boxes unless asked for" 0 "$npm" "ISSUES=$dash"
did "issue create"; didnt "Renovate"

check "no issues in the repository fails the job" 1 "$npm" ISSUES=off
check "no issues and nothing found passes" 0 "" BLOCKED=false ISSUES=off
check "a broken scan fails" 1 "" BLOCKED=
didnt "issue"
check "findings that cannot be read fail" 1 ""
exit "$failures"
