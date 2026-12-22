#!/usr/bin/env bash
# Pushes the scanned archive unchanged: first by digest, then each tag onto it.
set -euo pipefail
: "${IMAGE:?}" "${ARCHIVE:?}" "${DIGEST_ONLY:?}" "${DIGEST_DIR:?}" "${GITHUB_OUTPUT:?}"

image="$(printf '%s' "$IMAGE" | tr '[:upper:]' '[:lower:]')"
if [ "$DIGEST_ONLY" != true ] && [ -z "${TAGS:-}" ]; then
  echo "::error::the tag rules gave no tag, so there is nothing to publish"
  exit 1
fi

digest="$(skopeo inspect --raw "oci-archive:$ARCHIVE" | sha256sum | cut -d' ' -f1)"
skopeo copy --all --preserve-digests "oci-archive:$ARCHIVE" "docker://$image@sha256:$digest"

if [ "$DIGEST_ONLY" = true ]; then
  mkdir -p "$DIGEST_DIR"
  touch "$DIGEST_DIR/$digest"
else
  while IFS= read -r tag; do
    [ -n "$tag" ] || continue
    skopeo copy --all --preserve-digests "docker://$image@sha256:$digest" "docker://$tag"
  done <<< "$TAGS"
fi
echo "digest=sha256:$digest" >> "$GITHUB_OUTPUT"
