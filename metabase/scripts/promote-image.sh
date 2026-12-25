#!/usr/bin/env bash
# Copy an image between registries by digest; the digest is preserved, nothing is rebuilt.
#   Seed dev from upstream: scripts/promote-image.sh metabase/metabase:v0.66.1 <dev-repo-url> v0.66.1
#   Promote dev -> prod:    scripts/promote-image.sh <dev-repo-url>@sha256:<digest> <prod-repo-url> v0.66.1
# Prints the destination reference (<repo>@sha256:...) on the last line.
# Requires crane (github.com/google/go-containerregistry) and AWS credentials for the target account.
set -euo pipefail

SRC="${1:?source image}"
DEST_REPO="${2:?destination repository URL}"
TAG="${3:?tag to apply in destination, e.g. v0.66.1}"
REGION="${AWS_REGION:-ap-northeast-1}"
REGISTRY="${DEST_REPO%%/*}"

command -v crane >/dev/null || { echo "crane is required. On macOS: brew install crane. See https://github.com/google/go-containerregistry/tree/main/cmd/crane#installation" >&2; exit 1; }

aws ecr get-login-password --region "$REGION" | crane auth login "$REGISTRY" -u AWS --password-stdin >/dev/null
SRC_REGISTRY="${SRC%%/*}"
if [[ "$SRC_REGISTRY" == *.dkr.ecr.*.amazonaws.com && "$SRC_REGISTRY" != "$REGISTRY" ]]; then
  aws ecr get-login-password --region "$REGION" | crane auth login "$SRC_REGISTRY" -u AWS --password-stdin >/dev/null
fi

src_digest=$(crane digest "$SRC")
if [[ "$SRC" == *@sha256:* && "${SRC##*@}" != "$src_digest" ]]; then
  echo "FAIL: source digest mismatch" >&2
  exit 1
fi

# Tags are immutable in ECR: copy only if the tag is new; otherwise require the same digest.
if existing=$(crane digest "$DEST_REPO:$TAG" 2>/dev/null); then
  if [[ "$existing" != "$src_digest" ]]; then
    echo "FAIL: $DEST_REPO:$TAG already points to $existing, not $src_digest" >&2
    exit 1
  fi
  echo "already present: $DEST_REPO:$TAG = $existing" >&2
else
  crane copy "${SRC%@*}@$src_digest" "$DEST_REPO:$TAG"
fi

dest_digest=$(crane digest "$DEST_REPO:$TAG")
[[ "$dest_digest" == "$src_digest" ]] || { echo "FAIL: digest changed during copy" >&2; exit 1; }
echo "$DEST_REPO@$dest_digest"
