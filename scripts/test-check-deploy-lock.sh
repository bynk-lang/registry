#!/usr/bin/env bash
# Tests for scripts/check-deploy-lock.sh, over locks in the toolchain's layout.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
check() { DEPLOY_LOCK="$1" "$here/check-deploy-lock.sh" "$2" 2>"$work/err"; }
pass() { check "$@" || { cat "$work/err" >&2; echo "test-check-deploy-lock: $2 with $1 was refused" >&2; exit 1; }; }
refuse() { # refuse <lock> <env> <text the refusal says>
  if check "$1" "$2"; then echo "test-check-deploy-lock: $2 with $1 passed" >&2; exit 1; fi
  grep -q "$3" "$work/err" || { cat "$work/err" >&2; echo "test-check-deploy-lock: no \"$3\"" >&2; exit 1; }
}

cat >"$work/staging.lock" <<'LOCK'
version = 1

[environments.staging.r2_instances.registry-store.R2_STORE]
name = "registry-store-store-staging"

[environments.staging.ratelimit_instances.registry-store.RATELIMIT_ACCOUNT_LIMIT]
namespace_id = 1000
LOCK
printf 'version = 1\n\n[environments.staging.r2_instances.registry-store.R2_STORE]\nname = "x"\n' >"$work/no-limiters.lock"
printf 'version = 1\n[environments.staging\n' >"$work/broken.lock"

pass "$work/staging.lock" staging
refuse "$work/staging.lock" production "records no rate limiters for \`production\`"
refuse "$work/no-limiters.lock" staging "records no rate limiters"
refuse "$work/missing.lock" staging "records no rate limiters"
refuse "$work/broken.lock" staging "doesn't parse"
echo "test-check-deploy-lock: all passed"
