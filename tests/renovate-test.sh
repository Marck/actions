#!/usr/bin/env bash
# Tests run-renovate/run.sh with a stubbed gh. Needs bash and jq.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"

cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STATE/calls"
case "$1 $2" in
  "issue list") cat "$STATE/list" ;;
  "issue view") cat "$STATE/$3" ;;
  "issue edit") cp "$5" "$STATE/$3.new" ;;
  "issue comment") cp "$5" "$STATE/comment" ;;
esac
STUB
chmod +x "$tmp/bin/gh"

failures=0
fail() { echo "FAIL: $name: $1"; tail -n 40 "$tmp"/{calls,log,*.new,comment} 2> /dev/null; failures=1; }
# run <name> <want exit>, with the issue on stdin
run() {
  name="$1"
  local code=0
  rm -f "$tmp"/{calls,comment,*.new}
  cat > "$tmp/7"
  env PATH="$tmp/bin:$PATH" STATE="$tmp" ISSUE=7 GITHUB_REPOSITORY=o/app bash run-renovate/run.sh > "$tmp/log" 2>&1 || code=$?
  if [ "$code" = "$2" ]; then echo "ok: $name"; else fail "exit $code, want $2"; fi
}
has() { grep -qF -e "$2" "$tmp/$1" 2> /dev/null || fail "$1 has no '$2'"; }
hasnt() { ! grep -qF -e "$2" "$tmp/$1" 2> /dev/null || fail "$1 has '$2'"; }

renovate='{"is_bot": true, "login": "app/renovate"}'
echo "[{\"number\": 3, \"author\": $renovate}, {\"number\": 5, \"author\": $renovate}, {\"number\": 9, \"author\": {\"is_bot\": false, \"login\": \"renovate\"}}]" > "$tmp/list"
cat > "$tmp/5" <<'EOF'
Text with \ and `code`.
 - [ ] <!-- unpend-branch=renovate/app-1.x -->Update app to v1.2
 - [ ] <!-- unpend-branch=renovate/app-1.x-extra -->Update extra
- [ ] <!-- manual job -->Run again
EOF

run "one box is passed on" 0 <<'EOF'
| table |
- [x] <!-- run-renovate=unpend-branch=renovate/app-1.x -->Update app to v1.2
- [ ] <!-- run-renovate=manual job -->Look
EOF
has 5.new ' - [x] <!-- unpend-branch=renovate/app-1.x -->Update app to v1.2'
has 5.new ' - [ ] <!-- unpend-branch=renovate/app-1.x-extra -->'
has 5.new '- [ ] <!-- manual job -->'
diff <(sed 's/\[x\]/[ ]/' "$tmp/5.new") "$tmp/5" || fail "the rest of the dashboard changed"
hasnt 7.new '[x]'; has 7.new '| table |'; has comment '- Update app to v1.2'

run "the search box, with Windows line ends" 0 < <(printf -- '- [X] <!-- run-renovate=manual job -->Look\r\nend\r\n')
has 5.new '- [x] <!-- manual job -->'; hasnt 5.new '- [x] <!-- unpend'; hasnt 7.new '[X]'

run "a box that is gone is only reported" 0 <<'EOF'
- [x] <!-- run-renovate=unpend-branch=renovate/gone -->Update gone
EOF
hasnt calls 'issue edit 5'; has comment 'No longer waiting'; hasnt comment 'Passed on'; hasnt 7.new '[x]'

run "nothing ticked does nothing" 0 <<'EOF'
- [ ] <!-- run-renovate=manual job -->Look
- [x] something else
EOF
hasnt calls 'issue edit'; hasnt calls 'issue comment'

echo '[]' > "$tmp/list"
run "no dashboard fails" 1 <<'EOF'
- [x] <!-- run-renovate=manual job -->Look
EOF
hasnt calls 'issue edit'
exit "$failures"
