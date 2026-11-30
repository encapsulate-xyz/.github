#!/usr/bin/env bash
# Packages DIR (bin/, lib/, share/) as <project>/<component>/<version>/<component>-<version>-linux-<arch>.tar.gz
# with a manifest.txt, uploads it and its .sha256 (last, marking the package complete) and writes
# key, sha256 and uploaded to GITHUB_OUTPUT. A version that is already uploaded is never changed.
set -euo pipefail
# shellcheck source=SCRIPTDIR/../lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
: "${PROJECT:?}" "${COMPONENT:?}" "${VERSION:?}" "${DIR:?}" "${SOURCE:?}" "${PLATFORM:?}" "${ACL?}"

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
archive=$(basename "$key")
if object_exists "$key.sha256"; then
  echo "::notice::$key is already uploaded, keeping it"
  echo "uploaded=false" >>"$GITHUB_OUTPUT"
  exit 0
fi

{
  echo "project: $PROJECT"
  echo "component: $COMPONENT"
  echo "version: $VERSION"
  echo "platform: $PLATFORM"
  echo "source: $SOURCE"
  echo "files:"
  (cd "$DIR" && find . -type f ! -path ./manifest.txt | sort | sed 's|^\./|  - |')
} >"$DIR/manifest.txt"
chmod -R go-w "$DIR"
[[ -d $DIR/bin ]] && chmod -R a+rx "$DIR/bin"

work=$(mktemp -d)
tar -czf "$work/$archive" --sort=name --owner=0 --group=0 --numeric-owner -C "$DIR" .
(cd "$work" && sha256sum "$archive" >"$archive.sha256")
echo "::group::$archive"
tar -tvzf "$work/$archive"
echo "::endgroup::"

s3 s3 cp --only-show-errors "${acl_args[@]}" "$work/$archive" "s3://$STORAGE_BUCKET/$key"
s3 s3 cp --only-show-errors "${acl_args[@]}" "$work/$archive.sha256" "s3://$STORAGE_BUCKET/$key.sha256"

sha256=$(cut -d' ' -f1 "$work/$archive.sha256")
rm -rf "$work"
echo "::notice::uploaded $key (sha256 $sha256)"
echo "- \`$key\` from \`$SOURCE\`, sha256 \`$sha256\`" >>"$GITHUB_STEP_SUMMARY"
{
  echo "key=$key"
  echo "sha256=$sha256"
  echo "uploaded=true"
} >>"$GITHUB_OUTPUT"
