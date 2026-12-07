#!/usr/bin/env bash
# Refuse a deploy the committed `bynk.deploy.lock` can't carry: CI may not
# allocate a rate limiter's namespace id (it couldn't commit it), so a lock
# with no `<environment>` limiters fails `bynk deploy` only after the plan.
# This says why, and what to do, before anything is installed.
#
#   scripts/check-deploy-lock.sh <environment>
set -euo pipefail
env_name="$1"
here="$(cd "$(dirname "$0")/.." && pwd)"
lock="$here/bynk.deploy.lock"
python3 - "$lock" "$env_name" <<'PY' && exit 0
import sys, tomllib
lock, env = sys.argv[1:3]
try:
    with open(lock, "rb") as f:
        data = tomllib.load(f)
except FileNotFoundError:
    sys.exit(1)
recorded = data.get("environments", {}).get(env, {}).get("ratelimit_instances", {})
sys.exit(0 if recorded else 1)
PY
cat >&2 <<MSG
check-deploy-lock: bynk.deploy.lock records no rate limiters for \`$env_name\`.
CI can't allocate them, so this deploy would be refused. Run the environment's
first deploy locally and commit the lock it writes (README, "Deploying"):

  bynk deploy --env $env_name --secrets-file <$env_name's secrets>
  git add bynk.deploy.lock    # then open a PR

For a new environment, scripts/go-live.sh $env_name does this as part of going live.
MSG
exit 1
