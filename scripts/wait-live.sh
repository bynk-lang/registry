#!/usr/bin/env bash
# Wait until a registry just deployed answers with the new code.
#
# `bynk deploy` returns when Cloudflare has the new version, but for some seconds
# the old one can still answer. A check that runs at once may then be judging the
# old code: v0.2.0-rc.1's first staging run got a `404` for a route only the new
# code had.
#
# This asks `GET /_/account/me` with no credentials, which this code refuses with
# a `401`, until it has done so several times in a row. Code from before the `/_/`
# routes answers `404`, so for that upgrade it proves the switch. Between two
# versions that both have the route it proves only that the registry is up, and
# the run of answers is a pause for the switch to finish.
#
#   scripts/wait-live.sh <registry url>
set -euo pipefail

url="${1:?usage: wait-live.sh <registry url>}"
need="${WAIT_LIVE_NEED:-8}" # answers in a row
tries="${WAIT_LIVE_TRIES:-60}"
pause="${WAIT_LIVE_PAUSE:-2}"

row=0
for ((i = 1; i <= tries; i++)); do
  status="$(curl -s -o /dev/null -m 10 -w '%{http_code}' "${url%/}/_/account/me")" || status="${status:-000}"
  if [[ "$status" == 401 ]]; then row=$((row + 1)); else row=0; fi
  if ((row >= need)); then
    echo "wait-live.sh: $url answers with the new code ($need times in a row, after $i requests)"
    exit 0
  fi
  sleep "$pause"
done
echo "wait-live.sh: $url isn't answering as the new code does: /_/account/me was last $status, not 401" >&2
exit 1
