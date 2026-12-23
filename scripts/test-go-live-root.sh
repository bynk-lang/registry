#!/usr/bin/env bash
# Tests that go-live.sh never works on a live registry with keys or tokens that
# aren't that registry's. No network and no toolchain: `curl` and `bynk` are stubs.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
toolchain="$(tr -d '[:space:]' <"$here/../bynk-toolchain")"

mkdir -p "$work/bin"
# LIVE is the root key the registry serves, or a status it answers instead.
cat >"$work/bin/curl" <<'STUB'
#!/usr/bin/env bash
out=/dev/null url=""
while [[ $# -gt 0 ]]; do
  case "$1" in -o) out="$2"; shift ;; http*) url="$1" ;; esac
  shift
done
case "$url" in
  */config.json*)
    [[ "$LIVE" != 000 ]] || { printf 000; exit 6; }
    [[ "$LIVE" == ed25519:* ]] || { printf '%s' "$LIVE"; exit 0; }
    printf '{"keys":[{"key":"%s"}]}' "$LIVE" >"$out"; printf 200 ;;
  *) : >"$out"; printf 404 ;; # an unclaimed organisation: the operate token is known
esac
STUB
chmod +x "$work/bin/curl"

make_state() { # make_state <dir> <root>
  local s="$1/staging" d
  mkdir -p "$s/registry" "$s/tokens" "$1/toolchain/$toolchain"
  printf '#!/bin/sh\necho "bynk %s"\n' "${toolchain#v}" >"$1/toolchain/$toolchain/bynk"
  chmod +x "$1/toolchain/$toolchain/bynk"
  cat >"$s/settings" <<'SET'
CLOUDFLARE_ACCOUNT_ID=0000000000
HOST=registry.invalid
REGISTRY_ID=test-staging
GITHUB_CLIENT_ID=x
OWNER=someone
REPOSITORY=bynk-lang/registry
CONFORMANCE_ORG=bynk-conformance
NARROW_ORG=bynk-narrow
SET
  printf '%032d' 7 >"$s/delegate.key"
  d="ed25519:$(base64 <"$s/delegate.key" | tr -d '\n')"
  printf '{"id":"test-staging","dl":"_/dl","api":"_/api","keys":[{"key":"%s"}],"delegations":[{"key":"%s"}]}' "$2" "$d" >"$s/registry/config.json"
  printf 'bynk_test' >"$s/tokens/operate"
  python3 - "$s" <<'PY'
import hashlib, json, sys
h = hashlib.sha256(b"bynk_test").hexdigest()
json.dump([{"sha256": h, "organisations": [], "can": ["operate"]}], open(sys.argv[1] + "/registry-tokens.json", "w"))
PY
}
run() { # run <live> <state root> [args]
  local live="$1" root="$2"; shift 2
  env -u CI LIVE="$live" PATH="$work/bin:$PATH" "$here/go-live.sh" staging --state "$root" "$@" </dev/null >"$work/out" 2>&1
}
pass() { run "$@" || { cat "$work/out" >&2; echo "test-go-live-root: \"$name\" was refused" >&2; exit 1; }; }
refuse() { # refuse <text> <run's arguments>
  local want="$1"; shift
  if run "$@"; then cat "$work/out" >&2; echo "test-go-live-root: \"$name\" passed" >&2; exit 1; fi
  grep -q -- "$want" "$work/out" || { cat "$work/out" >&2; echo "test-go-live-root: \"$name\" doesn't say \"$want\"" >&2; exit 1; }
}

a="ed25519:AAAA" b="ed25519:BBBB"
make_state "$work/ok" "$a"
name="the live registry's own keys"; pass "$a" "$work/ok" --only verify
name="nothing live yet"; pass 404 "$work/ok" --only verify
name="another root key"; refuse "is live with the root key $b" "$b" "$work/ok" --only verify
name="another root key, replaced on purpose"; pass "$b" "$work/ok" --only verify --replace-root
name="a live registry that can't be reached"; refuse "couldn't reach" 000 "$work/ok" --only verify
name="a live registry that fails"; refuse "answered 503" 503 "$work/ok" --only verify

make_state "$work/no-tokens" "$a"; rm "$work/no-tokens/staging/registry-tokens.json"
name="no tokens"; refuse "has no .*registry-tokens.json" "$a" "$work/no-tokens" --only tokens
[[ ! -e "$work/no-tokens/staging/registry-tokens.json" ]] || { echo "test-go-live-root: tokens were made for a live registry" >&2; exit 1; }

make_state "$work/no-keys" "$a"; rm -r "$work/no-keys/staging/registry" "$work/no-keys/staging/delegate.key"
name="no keys"; refuse "has no .*config.json" "$a" "$work/no-keys" --only keys
[[ ! -e "$work/no-keys/staging/registry" ]] || { echo "test-go-live-root: keys were made for a live registry" >&2; exit 1; }

if env -u CI "$here/go-live.sh" production --replace-root >"$work/out" 2>&1 || ! grep -q "staging's alone" "$work/out"; then
  cat "$work/out" >&2; echo "test-go-live-root: production took --replace-root" >&2; exit 1
fi
echo "test-go-live-root: all passed"
