#!/usr/bin/env bash
# Copies files out of IMAGE into DIR following the rules in FILES and writes the image digest to
# GITHUB_OUTPUT.
set -euo pipefail
# shellcheck source=SCRIPTDIR/../lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
: "${IMAGE:?}" "${FILES:?}" "${DIR:?}" "${PLATFORM:?}"

[[ $IMAGE =~ ^[a-z0-9][a-z0-9._/:-]*:[A-Za-z0-9._-]+$ ]] || fail "image must be <name>:<tag>: '$IMAGE'"
platform_arch "$PLATFORM" >/dev/null
[[ ! -e $DIR || -z $(ls -A "$DIR") ]] || fail "$DIR is not empty"

# check every rule before pulling the image
sources=()
dests=()
while IFS= read -r line; do
  parse_rule "$line"
  sources+=("$RULE_SRC")
  dests+=("$RULE_DEST")
done < <(rule_lines "$FILES")
((${#sources[@]})) || fail "no file rules given"

docker pull --quiet --platform "$PLATFORM" "$IMAGE"
digest=$(docker image inspect --format '{{index .RepoDigests 0}}' "$IMAGE")
container=$(docker create --platform "$PLATFORM" "$IMAGE")
mkdir -p "$DIR"
for i in "${!sources[@]}"; do
  mkdir -p "$(dirname "$DIR/${dests[i]}")"
  docker cp --follow-link "$container:${sources[i]}" "$DIR/${dests[i]}" \
    || { docker rm "$container" >/dev/null; fail "could not copy ${sources[i]} from $IMAGE"; }
  echo "${sources[i]} -> ${dests[i]}"
done
docker rm "$container" >/dev/null
docker image rm "$IMAGE" >/dev/null

echo "digest=$digest" >>"$GITHUB_OUTPUT"
