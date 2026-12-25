#!/usr/bin/env bash
# Scans one image, for every requested platform, and fails when a finding is at
# or above the cutoff. Called by action.yml; tests/scan-test.sh runs it with stubs.
set -euo pipefail

: "${IMAGE:?set the image input}"
: "${SYFT:?}" "${GRYPE:?}" "${OUT_DIR:?}"
CUTOFF="${CUTOFF:-critical}"
ONLY_FIXED="${ONLY_FIXED:-true}"
PLATFORMS="${PLATFORMS:-}"
SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/stdout}"
OUTPUT="${GITHUB_OUTPUT:-/dev/null}"
MAX_LINES=500

case "$CUTOFF" in
  negligible | low | medium | high | critical) ;;
  *) echo "::error::severity-cutoff must be negligible, low, medium, high or critical"; exit 1 ;;
esac
gate=(--fail-on "$CUTOFF")
rule="$CUTOFF or higher"
case "$ONLY_FIXED" in
  true) gate+=(--only-fixed); rule="$rule, with a fix available" ;;
  false) ;;
  *) echo "::error::only-fixed must be true or false"; exit 1 ;;
esac

mkdir -p "$OUT_DIR"
echo "reports=$OUT_DIR" >> "$OUTPUT"
IFS=', ' read -r -a platforms <<< "$PLATFORMS"
# No platform given: let Syft pick, which is the runner's own architecture.
[ "${#platforms[@]}" -gt 0 ] || platforms=("")

blocked=()
for platform in "${platforms[@]}"; do
  name="${platform:-default}"
  slug="${name//\//-}"
  args=()
  [ -z "$platform" ] || args=(--platform "$platform")

  # The native format keeps every detail for Grype; SPDX is the one to publish.
  "$SYFT" scan ${args[@]+"${args[@]}"} "$IMAGE" \
    -o "syft-json=$OUT_DIR/$slug.syft.json" \
    -o "spdx-json=$OUT_DIR/sbom-$slug.spdx.json"

  # First everything, for the report. Then the gate, which may ignore unfixed ones.
  "$GRYPE" "sbom:$OUT_DIR/$slug.syft.json" -o "table=$OUT_DIR/$slug.txt" -o "json=$OUT_DIR/$slug.grype.json"
  code=0
  "$GRYPE" "sbom:$OUT_DIR/$slug.syft.json" -o table "${gate[@]}" > "$OUT_DIR/$slug.gate.txt" || code=$?
  case "$code" in
    0) verdict="passed" ;;
    2) verdict="blocked"; blocked+=("$name") ;; # Grype's code for "threshold reached"
    *) echo "::error::Grype failed with exit code $code"; exit "$code" ;;
  esac

  cat "$OUT_DIR/$slug.txt"
  {
    echo "## Vulnerabilities, $name: $verdict"
    echo "Blocks on: $rule."
    echo '```'
    head -n "$MAX_LINES" "$OUT_DIR/$slug.txt"
    echo '```'
    if [ "$(wc -l < "$OUT_DIR/$slug.txt")" -gt "$MAX_LINES" ]; then
      echo "Cut at $MAX_LINES lines; the job log has the full list."
    fi
  } >> "$SUMMARY"
done

if [ "${#blocked[@]}" -gt 0 ]; then
  echo "blocked=true" >> "$OUTPUT"
  echo "::error::Vulnerabilities found ($rule) in: ${blocked[*]}"
  exit 1
fi
echo "blocked=false" >> "$OUTPUT"
