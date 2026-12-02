#!/usr/bin/env bash
# Packages DIR (bin/, lib/, share/) as <project>/<component>/<version>/<component>-<version>-linux-<arch>.tar.gz
# and uploads it, its .sha256 and its .manifest.txt (last, marking the package complete). A package already
# uploaded from the same RECIPE is kept. One uploaded from another recipe is copied to
# <version>/replaced/<time>/ and replaced. Writes key, sha256, uploaded and replaced to GITHUB_OUTPUT.
set -euo pipefail
# shellcheck source=SCRIPTDIR/../lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
: "${PROJECT:?}" "${COMPONENT:?}" "${VERSION:?}" "${DIR:?}" "${SOURCE:?}" "${PLATFORM:?}" "${ACL?}" "${RECIPE?}"

[[ $PROJECT =~ $NAME_RE ]] || fail "project is malformed: '$PROJECT'"
[[ $COMPONENT =~ $NAME_RE ]] || fail "component is malformed: '$COMPONENT'"
[[ $VERSION =~ $VERSION_RE ]] || fail "version is malformed: '$VERSION'"
arch=$(platform_arch "$PLATFORM")
[[ -d $DIR && -n $(ls -A "$DIR") ]] || fail "$DIR is missing or empty"
extra=$(find "$DIR" -mindepth 1 -maxdepth 1 ! -name bin ! -name lib ! -name share)
[[ -z $extra ]] || fail "the package may only hold bin/, lib/ and share/, not: $extra"
acl_args=()
if [[ -n $ACL ]]; then
  [[ $ACL =~ ^[a-z-]+$ ]] || fail "acl is malformed: '$ACL'"
  acl_args=(--acl "$ACL")
fi
storage_init

key=$(package_key "$PROJECT" "$COMPONENT" "$VERSION" "$arch")
manifest=$(manifest_key "$key")
archive=$(basename "$key")
recipe_sha=$(recipe_sha256 "$RECIPE")
state=$(package_state "$key" "$recipe_sha")
case $state in
  same)
    echo "::notice::$key is already uploaded from the same recipe, keeping it"
    {
      echo "uploaded=false"
      echo "replaced=false"
    } >>"$GITHUB_OUTPUT"
    exit 0
    ;;
  changed) echo "::notice::$key was uploaded from another recipe, replacing it" ;;
esac

{
  echo "project: $PROJECT"
  echo "component: $COMPONENT"
  echo "version: $VERSION"
  echo "platform: $PLATFORM"
  echo "source: $SOURCE"
  echo "published: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "recipe_sha256: $recipe_sha"
  echo "recipe:"
  rule_lines "$RECIPE" | sed 's/^/  /'
  echo "files:"
  (cd "$DIR" && find . -type f ! -path ./manifest.txt | sort | sed 's|^\./|  - |')
} >"$DIR/manifest.txt"
chmod -R go-w "$DIR"
[[ -d $DIR/bin ]] && chmod -R a+rx "$DIR/bin"

work=$(mktemp -d)
tar -czf "$work/$archive" --sort=name --owner=0 --group=0 --numeric-owner -C "$DIR" .
(cd "$work" && sha256sum "$archive" >"$archive.sha256")
cp "$DIR/manifest.txt" "$work/manifest.txt"
echo "::group::$archive"
tar -tvzf "$work/$archive"
cat "$work/manifest.txt"
echo "::endgroup::"

if [[ $state == changed ]]; then
  # keep the replaced package for the record; copies are private
  old="$(dirname "$key")/replaced/$(date -u +%Y%m%dT%H%M%SZ)"
  for object in "$key" "$key.sha256" "$manifest"; do
    if object_exists "$object"; then
      s3 s3 cp --only-show-errors "s3://$STORAGE_BUCKET/$object" "s3://$STORAGE_BUCKET/$old/$(basename "$object")"
    fi
  done
  echo "::notice::copied the replaced package to $old/"
fi

# the manifest goes last, so it marks the package as complete
s3 s3 cp --only-show-errors "${acl_args[@]}" "$work/$archive" "s3://$STORAGE_BUCKET/$key"
s3 s3 cp --only-show-errors "${acl_args[@]}" "$work/$archive.sha256" "s3://$STORAGE_BUCKET/$key.sha256"
s3 s3 cp --only-show-errors "${acl_args[@]}" "$work/manifest.txt" "s3://$STORAGE_BUCKET/$manifest"

sha256=$(cut -d' ' -f1 "$work/$archive.sha256")
rm -rf "$work"
replaced=false
[[ $state == changed ]] && replaced=true
echo "::notice::uploaded $key (sha256 $sha256, replaced $replaced)"
echo "- \`$key\` from \`$SOURCE\`, sha256 \`$sha256\`, replaced $replaced" >>"$GITHUB_STEP_SUMMARY"
{
  echo "key=$key"
  echo "sha256=$sha256"
  echo "uploaded=true"
  echo "replaced=$replaced"
} >>"$GITHUB_OUTPUT"
