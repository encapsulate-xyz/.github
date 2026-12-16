#!/usr/bin/env bash
# Deletes the <project>/<component>/<version>/ folders except the KEEP most recently published ones and
# the versions in PROTECT, a JSON list.
set -euo pipefail
# shellcheck source=SCRIPTDIR/../lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
: "${PROJECT:?}" "${COMPONENT:?}" "${KEEP:?}" "${PROTECT:?}"

[[ $PROJECT =~ $NAME_RE ]] || fail "project is malformed: '$PROJECT'"
[[ $COMPONENT =~ $NAME_RE ]] || fail "component is malformed: '$COMPONENT'"
[[ $KEEP =~ ^[1-9][0-9]*$ ]] || fail "keep must be a whole number of at least 1: '$KEEP'"
jq -e 'type == "array" and length > 0 and all(.[]; type == "string" and . != "")' <<<"$PROTECT" >/dev/null \
  || fail "protect must be a JSON list with at least one version: '$PROTECT'"
storage_init

prefix="$PROJECT/$COMPONENT/"
objects=$(s3 s3api list-objects-v2 --bucket "$STORAGE_BUCKET" --prefix "$prefix" --output json) \
  || fail "could not list $prefix"

# A version's age is that of its newest object, so one that is being uploaded counts as the newest and
# one that was only partly deleted is still old. Folders without a package of this component are ignored.
# shellcheck disable=SC2016 # $prefix and the others are jq's, not the shell's
old=$(jq -r --arg prefix "$prefix" --arg component "$COMPONENT" --argjson keep "$KEEP" --argjson protect "$PROTECT" '
  [.Contents // [] | .[] | {path: (.Key | ltrimstr($prefix) | split("/")), time: .LastModified} | select(.path | length > 1)]
  | group_by(.path[0])
  | map({version: .[0].path[0], time: (map(.time) | max), names: map(.path[-1])})
  | map(select(.version as $v | any(.names[]; startswith("\($component)-\($v)-linux-"))))
  | sort_by(.time) | reverse | .[$keep:][].version
  | select(. as $v | $protect | index([$v]) | not)
' <<<"$objects")

if [[ -z $old ]]; then
  echo "::notice::nothing to prune in $prefix"
  exit 0
fi

while IFS= read -r version; do
  [[ $version =~ $VERSION_RE ]] || fail "unexpected version folder: '$prefix$version'"
  # manifests first: without one the package counts as missing, so if this stops halfway a version that
  # is needed again is published again
  s3 s3 rm --only-show-errors --recursive --exclude '*' --include '*.manifest.txt' "s3://$STORAGE_BUCKET/$prefix$version/"
  s3 s3 rm --only-show-errors --recursive "s3://$STORAGE_BUCKET/$prefix$version/"
  echo "::notice::deleted $prefix$version/"
  echo "- deleted \`$prefix$version/\`" >>"$GITHUB_STEP_SUMMARY"
done <<<"$old"
