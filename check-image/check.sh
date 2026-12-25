#!/usr/bin/env bash
# Decides what to do with the findings of one published image: rebuild, tell, or
# nothing. Called by action.yml; tests/check-test.sh runs it with a stubbed gh.
set -euo pipefail
: "${IMAGE:?}" "${CUTOFF:?}" "${REPORTS:?}" "${GITHUB_REPOSITORY:?}"
SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/stdout}"
RUN_URL="${GITHUB_SERVER_URL:-https://github.com}/$GITHUB_REPOSITORY/actions/runs/${GITHUB_RUN_ID:-0}"
TITLE="Vulnerabilities with a fix in $IMAGE"
export GH_REPO="$GITHUB_REPOSITORY"

case "${BLOCKED:-}" in
  true | false) ;;
  *) echo "::error::the scan itself failed, so nothing is known about $IMAGE"; exit 1 ;;
esac

# One line per package: severity, type, name, version, fixed version, IDs, and since
# when its oldest fix exists (empty when the report does not say).
findings="$(jq -rs --arg cutoff "$CUTOFF" '
  ["negligible", "low", "medium", "high", "critical"] as $order
  | [ .[].matches[]
      | (.vulnerability.severity | ascii_downcase) as $s
      | select(.vulnerability.fix.state == "fixed")
      | select(($order | index($s) // -1) >= ($order | index($cutoff)))
      | { rank: ($order | index($s)), severity: $s, type: .artifact.type, name: .artifact.name,
          version: .artifact.version, fix: (.vulnerability.fix.versions[0] // "?"), id: .vulnerability.id,
          since: (.vulnerability.fix.available[0]?.date // "") } ]
  | group_by([.type, .name, .version])
  | map((max_by(.rank)) + { ids: (map(.id) | unique), since: (map(.since) | min) })
  | sort_by([-.rank, .type, .name])[]
  | [.severity, .type, .name, .version, .fix,
     (.ids[0:3] | join(", ")) + (if (.ids | length) > 3 then " and \((.ids | length) - 3) more" else "" end), .since]
  | @tsv' "$REPORTS"/*.grype.json)"
if [ "$BLOCKED" = true ] && [ -z "$findings" ]; then
  echo "::error::the scan reported findings, but none could be read from its report"
  exit 1
fi

system="$(awk -F'\t' '$2 ~ /^(deb|apk|rpm)$/' <<< "$findings")"
other="$(awk -F'\t' 'NF && $2 !~ /^(deb|apk|rpm)$/' <<< "$findings")"
tell="$other"
note=""
if [ -n "$system" ] && [ -z "${REBUILD_WORKFLOW:-}" ]; then
  tell="$findings"
elif [ -n "$system" ]; then
  # Tell as well when last week's rebuild failed, or did not bring a fix that is over
  # two weeks old. A newer fix may not have reached the base image yet.
  week="$(jq -rn 'now - 8 * 86400 | strftime("%Y-%m-%d")')"
  old="$(jq -rn 'now - 14 * 86400 | strftime("%Y-%m-%d")')"
  earlier="$(gh run list --workflow "$REBUILD_WORKFLOW" --event workflow_dispatch --user 'github-actions[bot]' \
    --created ">=$week" --limit 1 --json url,conclusion --jq '.[0] // empty | [.url, .conclusion] | @tsv')"
  overdue="$(awk -F'\t' -v old="$old" '$7 < old' <<< "$system")"
  gh workflow run "$REBUILD_WORKFLOW" --ref "$BRANCH" -f no-cache=true
  echo "Started a rebuild with $REBUILD_WORKFLOW for the system packages." | tee -a "$SUMMARY"
  if [ -n "$earlier" ] && { [ "${earlier#*$'\t'}" != success ] || [ -n "$overdue" ]; }; then
    tell="$findings"
    note="The [previous rebuild](${earlier%%$'\t'*}) did not fix the system packages. Another one has started."
  fi
fi

# Only an issue this workflow opened: anyone can open one with the same title.
if issues="$(gh issue list --state open --limit 200 --json number,title,author,body)"; then
  issue="$(jq -r --arg t "$TITLE" '[.[] | select(.title == $t and .author.is_bot)][0].number // empty' <<< "$issues")"
else
  issue=unavailable
  issues='[]'
fi

if [ -z "$tell" ]; then
  echo "Nothing to report for $IMAGE." | tee -a "$SUMMARY"
  case "$issue" in
    "" | unavailable) ;;
    *) gh issue close "$issue" --comment "Solved, or being solved by a rebuild: [last check]($RUN_URL)." ;;
  esac
  exit 0
fi

# Boxes that run-renovate passes on to Renovate's dashboard: one for every update it
# holds back. The marker in front of a box is Renovate's own, so it can be found again.
renovate=""
if [ "${RUN_RENOVATE:-}" = true ]; then
  renovate="$(jq -r --arg skip "${RENOVATE_SKIP:-}" '
    ($skip | split(" ")) as $skip
    | [.[] | select(.author.login == "app/renovate")] | max_by(.number) // empty
    | "#\(.number)" as $dashboard
    | [ .body | split("\n")[]
        | capture("^\\s*- \\[[ x]\\] <!-- (?<key>(approve|approvePr|unlimit|unpend|unschedule)-branch=(?<branch>\\S+)) -->(?<title>.*?)\r?$") ]
    | "", "### Let Renovate fix it", "",
      (if length > 0 then "Renovate is holding these updates back. Tick one to install it now, without the usual wait. Nobody has checked which one brings the fix."
       else "Renovate is not holding back any update, so the fix may not be released yet." end), "",
      (.[] | if IN(.branch; $skip[]) then "- \(.title) (only from the dashboard, \($dashboard))"
             else "- [ ] <!-- run-renovate=\(.key) -->\(.title)" end),
      "- [ ] <!-- run-renovate=manual job -->Let Renovate look for new versions now"' <<< "$issues")"
fi

body="$(
  echo "The weekly check found vulnerabilities ($CUTOFF or higher) in \`$IMAGE\` that have a fix, but that a rebuild does not solve by itself."
  [ -z "$note" ] || printf '\n%s\n' "$note"
  printf '\n| Severity | Type | Package | Installed | Fixed in | IDs |\n|---|---|---|---|---|---|\n'
  head -n 100 <<< "$tell" | awk -F'\t' '{ printf "| %s | %s | `%s` | %s | %s | %s |\n", $1, $2, $3, $4, $5, $6 }'
  [ -z "$renovate" ] || printf '%s\n' "$renovate"
  printf '\n[Last check](%s). This issue is updated every week and closes itself.\n' "$RUN_URL"
)"
printf '%s\n' "$body" >> "$SUMMARY"

case "$issue" in
  unavailable)
    # No issues in this repository. A failed scheduled run sends a mail instead.
    echo "::error::$IMAGE has vulnerabilities with a fix, see the job summary"
    exit 1
    ;;
  "")
    args=()
    [ -z "${ASSIGNEE:-}" ] || args=(--assignee "$ASSIGNEE")
    gh issue create --title "$TITLE" --body "$body" ${args[@]+"${args[@]}"}
    ;;
  *) gh issue edit "$issue" --body "$body" ;;
esac
