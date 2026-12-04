#!/usr/bin/env bash
# Inputs via env: IMAGE, EXTRA_IMAGE (optional), DOCKERFILE, CONTEXT, BUILD_ARGS, APP.
# With BUILD_CACHE_REGISTRY set (ARC runners in the Hetzner cluster export it), the
# build runs in a docker-container builder and reads/writes a layer cache in that
# registry; the image is pushed straight from buildkit. Without it, plain
# `docker buildx build` on the default builder, tagging and pushing happen later.
set -euo pipefail

# `args` used to be interpolated into the script body, so workflows pass it with
# shell quoting and backslash-newline continuations; eval keeps that contract.
extra_args=()
if [ -n "${BUILD_ARGS:-}" ]; then
  eval "extra_args=($BUILD_ARGS)"
fi

if [ -z "${BUILD_CACHE_REGISTRY:-}" ]; then
  docker buildx build --tag "$IMAGE" --file "$DOCKERFILE" "$CONTEXT" "${extra_args[@]}"
  exit 0
fi

builder=packhelp-cache
if ! docker buildx inspect "$builder" >/dev/null 2>&1; then
  config=$(mktemp)
  cat > "$config" <<TOML
[registry."${BUILD_CACHE_REGISTRY}"]
  http = true
  insecure = true
TOML
  docker buildx create --name "$builder" --driver docker-container \
    --driver-opt network=host --config "$config" >/dev/null
fi

branch=$(printf '%s' "${GITHUB_HEAD_REF:-${GITHUB_REF_NAME:-main}}" | tr -c 'A-Za-z0-9_.-' '-' | cut -c1-120)
default_branch=${DEFAULT_BRANCH:-main}
cache_repo="${BUILD_CACHE_REGISTRY}/cache/${APP}"

set -- --builder "$builder" --push --tag "$IMAGE"
[ -n "${EXTRA_IMAGE:-}" ] && set -- "$@" --tag "$EXTRA_IMAGE"
set -- "$@" \
  --cache-from "type=registry,ref=${cache_repo}:${branch}" \
  --cache-from "type=registry,ref=${cache_repo}:${default_branch}" \
  --cache-to "type=registry,ref=${cache_repo}:${branch},mode=max,image-manifest=true,oci-mediatypes=true,ignore-error=true"

echo "[INFO] buildkit layer cache: ${cache_repo}:${branch} (fallback :${default_branch})"
docker buildx build "$@" --file "$DOCKERFILE" "$CONTEXT" "${extra_args[@]}"
echo "pushed=true" >> "${GITHUB_OUTPUT:-/dev/null}"
