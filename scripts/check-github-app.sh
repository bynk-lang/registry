#!/usr/bin/env bash
# Ask GitHub whether a stored App id and private key are a pair, and are the App
# expected. Nothing else shows it before an organisation claim fails: a wrong
# pair is well-formed, and the registry answers `502 github` with it (staging,
# 23 December 2026). Changes nothing; prints the key's public fingerprint, as
# GitHub's App page shows it, and never the key.
#
#   scripts/check-github-app.sh <state dir> <slug>
#
# <state dir> holds `github-app-id` and `github-app-key.b64` (base64 PKCS#8 DER),
# as go-live.sh keeps them. GITHUB_API is for the test alone.
set -euo pipefail
[[ $# == 2 ]] || { echo "usage: check-github-app.sh <state dir> <slug>" >&2; exit 2; }
state="$1" slug="$2" api="${GITHUB_API:-https://api.github.com}"
refuse() { echo "check-github-app: $*" >&2; exit 1; }
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
chmod 700 "$work"

id="$(tr -d '[:space:]' <"$state/github-app-id")"
openssl base64 -d -A -in "$state/github-app-key.b64" -out "$work/key.der"
openssl pkey -inform DER -in "$work/key.der" -out "$work/key.pem" 2>/dev/null || refuse "$state/github-app-key.b64 isn't a base64 PKCS#8 key"
fingerprint="SHA256:$(openssl pkey -in "$work/key.pem" -pubout -outform DER | openssl dgst -sha256 -binary | openssl base64 -A)"
b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
now="$(date +%s)"
body="$(printf '{"alg":"RS256","typ":"JWT"}' | b64url).$(printf '{"iat":%s,"exp":%s,"iss":"%s"}' "$((now - 60))" "$((now + 540))" "$id" | b64url)"
signature="$(printf '%s' "$body" | openssl dgst -sha256 -sign "$work/key.pem" | b64url)"
# The JWT goes through a file, never argv.
printf 'authorization: Bearer %s.%s\n' "$body" "$signature" >"$work/auth"
status="$(curl -s -o "$work/app.json" -w '%{http_code}' --max-time 20 -H @"$work/auth" \
  -H 'user-agent: bynk-registry' -H 'accept: application/vnd.github+json' "$api/app")" || status=000
rerun="Remove $state/github-app-id and $state/github-app-key.b64, and run the phase again to be asked for them"
case "$status" in
  200) ;;
  401) refuse "GitHub refuses App id $id with the key $fingerprint: they aren't a pair. Compare them with https://github.com/apps/$slug's settings. $rerun" ;;
  *) refuse "GitHub answered $status when asked about App id $id" ;;
esac
is="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["slug"])' "$work/app.json")"
[[ "$is" == "$slug" ]] || refuse "App id $id is \`$is\`, not this environment's \`$slug\` (bynk.toml, GITHUB_APP_SLUG). $rerun"
echo "$slug, App id $id, key $fingerprint"
