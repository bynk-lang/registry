#!/usr/bin/env bash
# S0 spike for design/2026-12-13-github-claims.md: checks what GitHub's API
# really answers for the GitHub App design (A1), against a SANDBOX
# organisation and a SANDBOX App only. NOT FOR MERGING; run by hand.
#
#   SANDBOX_CONFIRM=<org> scripts/spike-github-app.sh \
#       --org <sandbox-org> --app-id <id> --key <app.pem> --member <login> \
#       [--non-member <login>] [--team <slug>]
#   SANDBOX_CONFIRM=<org> scripts/spike-github-app.sh --org <sandbox-org> --teardown
#
# Needs bash, curl, openssl and jq. It makes GET requests plus one POST that
# mints an installation token (revoked again when the run ends; --teardown
# revokes any left over). It never prints the key, the JWT or a token: every
# line it prints is filtered, and tokens and the JWT live only in 0600 files
# in a private state directory.
set -euo pipefail

api_base="${GITHUB_API_BASE:-https://api.github.com}"
org="" app_id="" key="" member="" non_member="" team="" teardown=0
state_dir="${SPIKE_STATE_DIR:-${XDG_RUNTIME_DIR:-/tmp}/bynk-s0-spike}"

die() { echo "error: $*" >&2; exit 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --org) org="${2:-}"; shift 2 ;;
    --app-id) app_id="${2:-}"; shift 2 ;;
    --key) key="${2:-}"; shift 2 ;;
    --member) member="${2:-}"; shift 2 ;;
    --non-member) non_member="${2:-}"; shift 2 ;;
    --team) team="${2:-}"; shift 2 ;;
    --teardown) teardown=1; shift ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done

for tool in curl openssl jq; do command -v "$tool" >/dev/null || die "$tool is required"; done
[ -n "$org" ] || die "--org is required"
[ "${SANDBOX_CONFIRM:-}" = "$org" ] || die "refusing to run: SANDBOX_CONFIRM must equal the sandbox organisation name ($org)"
case "$org" in
  bynk|bynk-lang|bynk-probe|bynk-*) die "refusing: '$org' looks like a production name; use a throwaway organisation" ;;
esac
# Names go into URLs and file names unchecked otherwise.
valid() { [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,37}[A-Za-z0-9])?$ ]]; }
valid "$org" || die "--org isn't a GitHub login"
[ -z "$member" ] || valid "$member" || die "--member isn't a GitHub login"
[ -z "$non_member" ] || valid "$non_member" || die "--non-member isn't a GitHub login"
[ -z "$team" ] || [[ "$team" =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "--team isn't a team slug"

umask 077
mkdir -p "$state_dir"
chmod 700 "$state_dir"
token_file="$state_dir/installation-token"
auth_file="$state_dir/auth-header"

# Every printed line passes through here: anything shaped like a JWT or a
# GitHub token is replaced.
say() {
  printf '%s\n' "$*" | sed -E \
    -e 's/eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*/[JWT redacted]/g' \
    -e 's/(gh[pousr]|github_pat)_[A-Za-z0-9_]+/[token redacted]/g' \
    -e 's/-----BEGIN [A-Z ]+-----/[key redacted]/g'
}

revoke() {
  [ -s "$token_file" ] || return 0
  printf 'authorization: Bearer %s\n' "$(cat "$token_file")" >"$auth_file"
  local code
  code=$(curl -sS -o /dev/null -w '%{http_code}' -X DELETE -H @"$auth_file" \
    -H 'accept: application/vnd.github+json' -H 'user-agent: bynk-s0-spike' \
    "$api_base/installation/token" || echo 000)
  say "installation token revoked (HTTP $code)"
  rm -f "$token_file" "$auth_file"
}

if [ "$teardown" = 1 ]; then
  revoke
  rm -rf "$state_dir"
  cat <<EOF
Teardown. GitHub has no API for the rest, so by hand, in the browser, as an
owner of the SANDBOX organisation '$org':
  1. Settings > Developer settings > GitHub Apps > the sandbox App > Advanced:
     "Delete GitHub App".
  2. (If it stays) $org > Settings > GitHub Apps > Installed: Uninstall.
  3. $org > Settings > Danger zone > "Delete this organization".
  4. Delete the downloaded private key (.pem) from your machine.
EOF
  exit 0
fi

[ -n "$app_id" ] || die "--app-id is required"
[[ "$app_id" =~ ^[0-9]+$ ]] || die "--app-id must be a number"
[ -n "$key" ] || die "--key is required"
[ -r "$key" ] || die "--key isn't a readable file"
[ -n "$member" ] || die "--member is required"
trap 'revoke; rm -f "$state_dir/jwt-header" "$state_dir/body.json"' EXIT

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
now=$(date +%s)
header=$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)
payload=$(printf '{"iat":%s,"exp":%s,"iss":"%s"}' "$((now - 60))" "$((now + 540))" "$app_id" | b64url)
sig=$(printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -sign "$key" | b64url) \
  || die "couldn't sign with --key (PKCS#1 or PKCS#8 PEM expected)"
printf 'authorization: Bearer %s.%s.%s\n' "$header" "$payload" "$sig" >"$state_dir/jwt-header"

body="$state_dir/body.json"
status=""
# call <header-file> <method> <path> [curl args]: sets $status, writes $body.
call() {
  local hdr="$1" method="$2" path="$3"; shift 3
  status=$(curl -sS -o "$body" -w '%{http_code}' -X "$method" -H @"$hdr" \
    -H 'accept: application/vnd.github+json' -H 'x-github-api-version: 2022-11-28' \
    -H 'user-agent: bynk-s0-spike' "$@" "$api_base$path" || echo 000)
}
pass=0 fail=0
result() { # <PASS|FAIL|INFO|SKIP> <name> <detail>
  case "$1" in PASS) pass=$((pass + 1)) ;; FAIL) fail=$((fail + 1)) ;; esac
  say "$1  $2  ($3)"
}
field() { jq -r "$1 // empty" "$body" 2>/dev/null || true; }

jwt="$state_dir/jwt-header"

# 1. The App itself, and the permissions it holds.
call "$jwt" GET /app
if [ "$status" = 200 ]; then
  perms=$(jq -c '.permissions' "$body")
  members_perm=$(field '.permissions.members')
  repo_perms=$(jq -r '[.permissions | to_entries[] | select(.key | test("^(contents|issues|pull_requests|actions|administration)$")) | .key] | join(",")' "$body")
  if [ "$members_perm" = read ] || [ "$members_perm" = write ]; then
    result PASS "C1 App holds Members permission ($members_perm)" "GET /app: HTTP $status; permissions $perms"
  else
    result FAIL "C1 App lacks organisation permission Members: read" "GET /app: HTTP $status; permissions $perms"
  fi
  [ -z "$repo_perms" ] && result PASS "C1b no repository permission requested" "HTTP $status" \
    || result INFO "C1b repository permissions present: $repo_perms" "HTTP $status"
else
  result FAIL "C1 GET /app with the App JWT" "HTTP $status (check --app-id and --key)"
fi

# 2. The installation, found by organisation login and then by id.
call "$jwt" GET "/orgs/$org/installation"
inst="" acct=""
if [ "$status" = 200 ]; then
  inst=$(field '.id'); acct=$(field '.account.id')
  ttype=$(field '.target_type'); susp=$(field '.suspended_at')
  sel=$(field '.repository_selection')
  if [ "$ttype" = Organization ] && [ -z "$susp" ] && [ -n "$inst" ] && [ -n "$acct" ]; then
    result PASS "C2 GET /orgs/{org}/installation: account.id and installation id" "HTTP $status; target_type $ttype; repository_selection ${sel:-none}"
  else
    result FAIL "C2 installation is not an active Organization installation" "HTTP $status; target_type $ttype; suspended_at ${susp:-null}"
  fi
else
  result FAIL "C2 GET /orgs/{org}/installation (is the App installed on $org?)" "HTTP $status"
fi

if [ -n "$inst" ]; then
  call "$jwt" GET "/app/installations/$inst"
  if [ "$status" = 200 ] && [ "$(field '.account.id')" = "$acct" ]; then
    result PASS "C3 GET /app/installations/{id}: account.id equals the installation's" "HTTP $status"
  else
    result FAIL "C3 GET /app/installations/{id}" "HTTP $status"
  fi
  call "$jwt" GET "/app/installations/1"
  result INFO "C3b an installation id that isn't ours is refused or absent" "HTTP $status (expect 404 or 403)"
fi

# 3. Mint one installation token (the only non-GET), kept in a 0600 file.
if [ -n "$inst" ]; then
  call "$jwt" POST "/app/installations/$inst/access_tokens"
  if [ "$status" = 201 ]; then
    jq -r '.token' "$body" >"$token_file"
    printf 'authorization: Bearer %s\n' "$(cat "$token_file")" >"$auth_file"
    result PASS "C4 installation token minted (never printed)" "HTTP $status; permissions $(jq -c '.permissions' "$body")"
  else
    result FAIL "C4 POST /app/installations/{id}/access_tokens" "HTTP $status"
  fi
  rm -f "$body"
fi

if [ -s "$token_file" ]; then
  # 4. Membership of the person to test, by login and by organisation id.
  call "$auth_file" GET "/orgs/$org/memberships/$member"
  if [ "$status" = 200 ]; then
    role=$(field '.role'); state=$(field '.state'); uid=$(field '.user.id'); oid=$(field '.organization.id')
    result INFO "C5 membership of $member: role $role, state $state" "HTTP $status"
    if [ "$oid" = "$acct" ] && [ -n "$uid" ]; then
      result PASS "C5b membership answer carries organization.id equal to the installation's account.id and a user.id" "HTTP $status"
    else
      result FAIL "C5b membership organization.id / user.id missing or mismatched" "HTTP $status"
    fi
    call "$auth_file" GET "/organizations/$acct/memberships/$member"
    if [ "$status" = 200 ] && [ "$(field '.user.id')" = "$uid" ] && [ "$(field '.role')" = "$role" ]; then
      result PASS "C6 same answer addressed by organisation id" "GET /organizations/{org_id}/memberships/{username}: HTTP $status"
    else
      result FAIL "C6 GET /organizations/{org_id}/memberships/{username}" "HTTP $status"
    fi
    # 5. The same objects by numeric id.
    call "$auth_file" GET "/user/$uid"
    [ "$status" = 200 ] && [ "$(field '.login')" = "$member" ] \
      && result PASS "C7 GET /user/{id} answers for the person" "HTTP $status" \
      || result FAIL "C7 GET /user/{id} for the person" "HTTP $status"
    call "$auth_file" GET "/user/$acct"
    [ "$status" = 200 ] && [ "$(field '.type')" = Organization ] \
      && result PASS "C8 GET /user/{id} answers for the ORGANISATION (type Organization)" "HTTP $status" \
      || result FAIL "C8 GET /user/{id} for the organisation (D4 depends on it)" "HTTP $status; type $(field '.type')"
  else
    result FAIL "C5 membership of --member" "GET /orgs/{org}/memberships/{username}: HTTP $status (403 means the permission is missing)"
  fi

  if [ -n "$non_member" ]; then
    call "$auth_file" GET "/orgs/$org/memberships/$non_member"
    [ "$status" = 404 ] && result PASS "C9 a non-member is HTTP 404" "HTTP $status" \
      || result FAIL "C9 a non-member should be HTTP 404" "HTTP $status"
  else
    result SKIP "C9 non-member" "pass --non-member <login> to check"
  fi

  # 6. A no-repository installation: reachable by the App, and its repositories.
  call "$auth_file" GET /installation/repositories
  result INFO "C10 repositories visible to the installation: $(field '.total_count')" "HTTP $status"
  result SKIP "C10b a no-repository installation visible to an OWNER via a user token (A2 only)" "needs a user token; this script never handles one"

  # 7. The team API under an installation token.
  call "$auth_file" GET "/orgs/$org/teams"
  result INFO "C11 list teams under the installation token" "HTTP $status (403 means Members: read is not enough)"
  if [ -n "$team" ]; then
    call "$auth_file" GET "/orgs/$org/teams/$team/memberships/$member"
    result INFO "C12 team membership of $member in $team: $(field '.state') $(field '.role')" "HTTP $status (200 member, 404 not)"
  else
    result SKIP "C12 team membership" "pass --team <slug> to check"
  fi

  # 8. Rate limit, for the record.
  call "$auth_file" GET /rate_limit
  result INFO "C13 installation core limit $(field '.resources.core.limit'), remaining $(field '.resources.core.remaining')" "HTTP $status"
fi

say "---"
say "$pass PASS, $fail FAIL. Send these lines (they hold no secrets) to the maintainer's review."
say "Then run:  SANDBOX_CONFIRM=$org $0 --org $org --teardown"
[ "$fail" = 0 ]
