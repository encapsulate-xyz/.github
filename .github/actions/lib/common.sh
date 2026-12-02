# Helpers shared by the publish actions. Sourced, not run.

# to stderr, so an error raised inside $(...) still shows
fail() {
  echo "::error::$*" >&2
  exit 1
}

# shellcheck disable=SC2034 # used by the scripts that source this file
NAME_RE='^[a-z0-9][a-z0-9._-]*$'
# shellcheck disable=SC2034
VERSION_RE='^[0-9A-Za-z][0-9A-Za-z._-]*$'

# linux/amd64 -> amd64
platform_arch() {
  case $1 in
    linux/amd64 | linux/arm64) printf '%s' "${1#linux/}" ;;
    *) fail "unsupported platform: '$1'" ;;
  esac
}

# Checks one "<path in image> -> <bin|lib|share>/<name>" rule and sets RULE_SRC and RULE_DEST.
parse_rule() {
  [[ $1 =~ ^(/[^[:space:]]+)[[:space:]]+-\>[[:space:]]+((bin|lib|share)/[^[:space:]]+)$ ]] \
    || fail "file rule is malformed: '$1'"
  RULE_SRC=${BASH_REMATCH[1]}
  RULE_DEST=${BASH_REMATCH[2]}
  [[ /$RULE_SRC/ != */../* && /$RULE_DEST/ != */../* ]] || fail "file rule may not use '..': '$1'"
}

# Prints the rules in a multi-line string, trimmed, without empty lines and # comments.
rule_lines() {
  local line
  while IFS= read -r line; do
    line=$(sed -E 's/^[[:space:]]+|[[:space:]]+$//g' <<<"$line")
    [[ -z $line || $line == \#* ]] && continue
    printf '%s\n' "$line"
  done <<<"$1"
}

# <project> <component> <version> <arch> -> object path of the package
package_key() {
  printf '%s/%s/%s/%s-%s-linux-%s.tar.gz' "$1" "$2" "$3" "$2" "$3" "$4"
}

# <package key> -> object path of its manifest, next to it
manifest_key() {
  printf '%s.manifest.txt' "${1%.tar.gz}"
}

# sha256 of a recipe (what a package is built from, e.g. the file rules), ignoring blank lines,
# # comments and spaces around lines
recipe_sha256() {
  rule_lines "$1" | sha256sum | cut -d' ' -f1
}

# Sets up the aws CLI from STORAGE_BUCKET, STORAGE_REGION, STORAGE_ENDPOINT (empty means
# DigitalOcean Spaces in that region), AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY.
storage_init() {
  [[ -n ${STORAGE_BUCKET:-} ]] || fail "the bucket is not set"
  [[ ${STORAGE_REGION:-} =~ ^[a-z0-9-]+$ ]] || fail "the region is missing or malformed"
  STORAGE_ENDPOINT=${STORAGE_ENDPOINT:-https://$STORAGE_REGION.digitaloceanspaces.com}
  [[ $STORAGE_ENDPOINT =~ ^https://[a-z0-9.-]+$ ]] || fail "the endpoint is malformed"
  [[ -n ${AWS_ACCESS_KEY_ID:-} && -n ${AWS_SECRET_ACCESS_KEY:-} ]] || fail "the access key is not set"
  export AWS_DEFAULT_REGION=$STORAGE_REGION
  # newer AWS CLIs add checksums that S3-compatible stores may reject
  export AWS_REQUEST_CHECKSUM_CALCULATION=when_required AWS_RESPONSE_CHECKSUM_VALIDATION=when_required
  # a missing bucket also answers 404 for every object, which would read as "not uploaded yet"
  s3 s3api head-bucket --bucket "$STORAGE_BUCKET" >/dev/null \
    || fail "bucket $STORAGE_BUCKET does not exist or this key can't reach it"
}

s3() {
  aws --endpoint-url "$STORAGE_ENDPOINT" "$@"
}

# Succeeds when the object exists. Any error other than "not found" fails the step.
object_exists() {
  local err
  err=$(mktemp)
  if s3 s3api head-object --bucket "$STORAGE_BUCKET" --key "$1" >/dev/null 2>"$err"; then
    rm -f "$err"
    return 0
  fi
  if grep -q '(404)' "$err"; then
    rm -f "$err"
    return 1
  fi
  cat "$err" >&2
  rm -f "$err"
  fail "could not check for $1"
}

# <package key> <recipe sha256> -> prints new (no manifest, so not completely uploaded), same (uploaded
# from this recipe) or changed (uploaded from another recipe). The manifest is uploaded last.
package_state() {
  local manifest uploaded
  manifest=$(manifest_key "$1")
  if ! object_exists "$manifest"; then
    echo new
    return
  fi
  uploaded=$(s3 s3 cp --only-show-errors "s3://$STORAGE_BUCKET/$manifest" -) || fail "could not read $manifest"
  if [[ $(sed -n 's/^recipe_sha256: //p' <<<"$uploaded") == "$2" ]]; then
    echo same
  else
    echo changed
  fi
}
