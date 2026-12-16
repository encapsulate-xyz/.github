#!/usr/bin/env bash
# Writes the versions in the env files that have no package yet, or whose package was built from other
# file rules, to GITHUB_OUTPUT as a JSON list of {version, image, files} for a job matrix. {.yq.path} in
# the file rules is replaced with that value. Also writes in_use, all versions in the env files.
set -euo pipefail
# shellcheck source=SCRIPTDIR/../lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
: "${PROJECT:?}" "${COMPONENT:?}" "${VERSION_KEY:?}" "${IMAGE_KEY:?}" "${FILES:?}" "${BASE_FILE:?}" "${ENV_FILES:?}" "${PLATFORM:?}"

key_re='^(\.[A-Za-z0-9_]+)+$'
[[ $PROJECT =~ $NAME_RE ]] || fail "project is malformed: '$PROJECT'"
[[ $COMPONENT =~ $NAME_RE ]] || fail "component is malformed: '$COMPONENT'"
[[ $VERSION_KEY =~ $key_re ]] || fail "version_key is not a yq path: '$VERSION_KEY'"
[[ $IMAGE_KEY =~ $key_re ]] || fail "image_key is not a yq path: '$IMAGE_KEY'"
[[ -f $BASE_FILE ]] || fail "$BASE_FILE does not exist"
arch=$(platform_arch "$PLATFORM")
storage_init

vars=""
# the value at a yq path of the merged vars, or nothing
value() { yq -r "$1 // \"\"" - <<<"$vars"; }

substitute() {
  local text=$1 key val
  while [[ $text =~ \{(\.[A-Za-z0-9_.]+)\} ]]; do
    key=${BASH_REMATCH[1]}
    val=$(value "$key")
    [[ $val =~ ^[A-Za-z0-9._-]+$ ]] || fail "$key is missing or malformed: '$val'"
    text=${text//"{$key}"/$val}
  done
  printf '%s' "$text"
}

matrix='[]'
declare -A seen=()
for env_file in $ENV_FILES; do
  [[ -f $env_file ]] || fail "$env_file does not exist"
  # deep merge, like the playbooks' hash_behaviour = merge ($item is yq's, not the shell's)
  # shellcheck disable=SC2016
  vars=$(yq eval-all '. as $item ireduce ({}; . * $item)' "$BASE_FILE" "$env_file")

  version=$(value "$VERSION_KEY")
  image=$(value "$IMAGE_KEY")
  [[ $version =~ $VERSION_RE ]] || fail "$VERSION_KEY in $env_file is missing or malformed: '$version'"
  [[ $image =~ ^[a-z0-9][a-z0-9._/:-]*$ ]] || fail "$IMAGE_KEY for $env_file is missing or malformed: '$image'"

  rules=""
  while IFS= read -r line; do
    parse_rule "$line"
    # separate assignments, so a failed substitution stops the script
    src=$(substitute "$RULE_SRC")
    dest=$(substitute "$RULE_DEST")
    rules+="$src -> $dest"$'\n'
  done < <(rule_lines "$FILES")
  [[ -n $rules ]] || fail "no file rules given"

  # one package per version, so envs sharing a version must agree on what goes in it
  if [[ -v seen[$version] ]]; then
    [[ ${seen[$version]} == "$image"$'\n'"$rules" ]] \
      || fail "$version is used with a different image or files in $env_file"
    continue
  fi
  seen[$version]="$image"$'\n'"$rules"

  key=$(package_key "$PROJECT" "$COMPONENT" "$version" "$arch")
  recipe_sha=$(recipe_sha256 "$rules")
  state=$(package_state "$key" "$recipe_sha")
  case $state in
    same)
      echo "::notice::$key is already uploaded with the same file rules, keeping it"
      continue
      ;;
    changed) echo "::notice::the file rules of $key changed, it will be replaced" ;;
  esac
  matrix=$(jq -c --arg v "$version" --arg i "$image" --arg f "$rules" \
    '. + [{version: $v, image: $i, files: $f}]' <<<"$matrix")
done

echo "versions to publish: $(jq -r 'map(.version) | join(", ")' <<<"$matrix")"
{
  echo "matrix=$matrix"
  echo "count=$(jq length <<<"$matrix")"
  echo "in_use=$(jq -cn '$ARGS.positional' --args "${!seen[@]}")"
} >>"$GITHUB_OUTPUT"
