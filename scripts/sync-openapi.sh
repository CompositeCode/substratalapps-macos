#!/usr/bin/env bash
# Vendors the Platform API's OpenAPI document into the app (the input to
# swift-openapi-generator). The help center's API reference lives in the specs
# repository and fetches the contract itself.
#
#   scripts/sync-openapi.sh [SOURCE]
#
# SOURCE is a path or URL to openapi.yaml. Default: the API repo's main branch,
# which is what production runs (main deploys on merge). Writes
# Packages/SubstratalKit/Sources/SubstratalAPI/openapi.yaml.
# The API repo is private: set GH_TOKEN (or GITHUB_TOKEN) to a token that can
# read it, or curl gets a 404.
# Prints the spec's info.version. Exits 0 with "unchanged" when nothing moved,
# so the scheduled workflow can decide whether to open a pull request.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${1:-https://raw.githubusercontent.com/CompositeCode/substratalapps.com/main/docs/openapi.yaml}"
APP_COPY="$ROOT/Packages/SubstratalKit/Sources/SubstratalAPI/openapi.yaml"

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
if [[ "$SOURCE" =~ ^https?:// ]]; then
  token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
  auth=()
  [[ -n "$token" && "$SOURCE" == https://raw.githubusercontent.com/* ]] && auth=(-H "Authorization: Bearer $token")
  curl -fsSL "${auth[@]+"${auth[@]}"}" "$SOURCE" -o "$tmp"
else
  cp "$SOURCE" "$tmp"
fi

grep -q '^openapi: 3' "$tmp" || { echo "sync-openapi: $SOURCE is not an OpenAPI 3 document" >&2; exit 1; }

# swift-openapi-generator skips any property written `oneOf: [ { $ref: X }, { type: "null" } ]`
# ("Schema "null" is not supported"), dropping fields like UserSubscription.subscription.
# Those properties are optional, so a plain `$ref: X` decodes a JSON null to nil just the
# same. The API keeps the oneOf form because its contract tests validate the null.
# Only safe for optional properties: a rewritten property that's `required`, an
# array item, or a request field where null means "clear" would change meaning,
# so the rewritten lines are listed for the sync PR's reviewer.
perl -ne 'print STDERR "sync-openapi: nullable \$ref → \$ref: $_" if /oneOf: \[ ?\{ ?\$ref: "[^"]+" ?\}, ?\{ ?type: "?null"? ?\} ?\]/' "$tmp"
perl -pi -e 's/oneOf: \[ ?\{ ?(\$ref: "[^"]+") ?\}, ?\{ ?type: "?null"? ?\} ?\]/$1/g' "$tmp"
version="$(awk '/^info:/{f=1} f && /^  version:/{gsub(/"/,"",$2); print $2; exit}' "$tmp")"

mkdir -p "$(dirname "$APP_COPY")"
if [[ -f "$APP_COPY" ]] && cmp -s "$tmp" "$APP_COPY"; then
  echo "unchanged $version"
  exit 0
fi
cp "$tmp" "$APP_COPY"
chmod 644 "$APP_COPY"
echo "updated $version"
