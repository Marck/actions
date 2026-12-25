#!/usr/bin/env bash
# Ticks the same boxes on Renovate's dashboard as the ones ticked in the issue, which
# makes Renovate run. Called by action.yml; tests/renovate-test.sh stubs gh.
set -euo pipefail
: "${ISSUE:?}" "${GITHUB_REPOSITORY:?}"
export GH_REPO="$GITHUB_REPOSITORY"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

gh issue view "$ISSUE" --json body --jq .body > "$tmp/issue"
# The part between "run-renovate=" and " -->" is the marker of the dashboard box.
jq -Rn '[inputs | capture("^- \\[[xX]\\] <!-- run-renovate=(?<key>.+?) -->(?<title>.*?)\r?$")]' "$tmp/issue" > "$tmp/ticked"
if [ "$(jq length "$tmp/ticked")" = 0 ]; then
  echo "No box is ticked."
  exit 0
fi

# Only Renovate's own issue counts. The newest, because an old one can be left behind.
dashboard="$(gh issue list --state open --limit 200 --json number,author \
  | jq -r '[.[] | select(.author.login == "app/renovate") | .number] | max // empty')"
if [ -z "$dashboard" ]; then
  echo "::error::no open Renovate dashboard in $GITHUB_REPOSITORY"
  exit 1
fi
gh issue view "$dashboard" --json body --jq .body > "$tmp/dashboard"

# A box that is gone was already picked up, or has no update any more.
jq -Rn --slurpfile ticked "$tmp/ticked" '
  [inputs] as $lines
  | [$ticked[0][] | . as $t | "<!-- \($t.key) -->" as $mark
      | . + { mark: $mark, found: any($lines[]; test("^\\s*- \\[[ x]\\] ") and contains($mark)) }] as $all
  | { found: [$all[] | select(.found)], gone: [$all[] | select(.found | not)],
      body: ($lines | map(. as $l
        | if any($all[]; .mark as $m | $l | contains($m)) then sub("^(?<i>\\s*)- \\[ \\] "; "\(.i)- [x] ") else . end)
        | join("\n")) }' "$tmp/dashboard" > "$tmp/result"

if [ "$(jq '.found | length' "$tmp/result")" -gt 0 ]; then
  jq -r .body "$tmp/result" > "$tmp/new"
  gh issue edit "$dashboard" --body-file "$tmp/new"
fi

# Untick, so a box can be used again.
sed -E 's/^- \[[xX]\] (<!-- run-renovate=)/- [ ] \1/' "$tmp/issue" > "$tmp/unticked"
gh issue edit "$ISSUE" --body-file "$tmp/unticked"
jq -r --arg d "#$dashboard" '
  (if (.found | length) > 0 then "Passed on to Renovate:", (.found[] | "- \(.title)"),
    "", "It merges by itself where the Renovate settings allow that, and otherwise waits in a pull request. Progress is on the dashboard, \($d)." else empty end),
  (if (.gone | length) > 0 then "", "No longer waiting, so nothing to start (see \($d)):", (.gone[] | "- \(.title)") else empty end)' \
  "$tmp/result" > "$tmp/comment"
cat "$tmp/comment"
gh issue comment "$ISSUE" --body-file "$tmp/comment"
