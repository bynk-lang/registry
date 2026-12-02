#!/usr/bin/env bash
# The registry-id policy's decisions (R6.2, bynk-lang/bynk#2413), on given ids.
#
#   scripts/test-registry-id.sh
set -euo pipefail
policy="$(cd "$(dirname "$0")" && pwd)/registry-id.sh"
failed=0

accepts() { # accepts <env> <id>
  if "$policy" decide "$@" >/dev/null 2>&1; then
    echo "  pass  accepts $*"
  else
    echo "  FAIL  accepts $*: it was refused"
    failed=1
  fi
}
refuses() { # refuses <env> <id> [<what>]: and the refusal says why, naming the id
  local err
  if err="$("$policy" decide "$@" 2>&1 >/dev/null)"; then
    echo "  FAIL  refuses $*: it was accepted"
    failed=1
  elif [[ "$err" != *"\`$2\`"* ]]; then
    echo "  FAIL  refuses $*: the refusal doesn't name the id: $err"
    failed=1
  else
    echo "  pass  refuses $*"
  fi
}
refuses_with() { # refuses_with <text> <env> <id> <what>: the refusal contains <text>
  local text="$1" err
  shift
  if err="$("$policy" decide "$@" 2>&1 >/dev/null)"; then
    echo "  FAIL  refuses $*: it was accepted"
    failed=1
  elif [[ "$err" != *"$text"* ]]; then
    echo "  FAIL  refuses $*: the refusal doesn't say \`$text\`: $err"
    failed=1
  else
    echo "  pass  refuses $* (says \`$text\`)"
  fi
}

accepts production bynk
accepts staging bynk-lang-staging
accepts staging bynk-staging
refuses production bynk-lang
refuses production bynk-lang-staging
refuses production Bynk
refuses production bynk-fixture
refuses production " bynk"
refuses production "bynk "
refuses production ""
refuses staging bynk
# The same id from an existing registry directory is refused, and says so.
refuses_with "the registry directory ~/.bynk-registry/production/registry" production bynk-lang "the registry directory ~/.bynk-registry/production/registry"
refuses_with "mv ~/.bynk-registry/production" production bynk-lang x
refuses_with "re-signing every line" production bynk-lang x
refuses_with "only production may use it" staging bynk x
# Anything else is a usage error, not a pass.
if "$policy" decide qa bynk >/dev/null 2>&1; then echo "  FAIL  an unknown environment was accepted"; failed=1; else echo "  pass  refuses an unknown environment"; fi
if "$policy" decide production >/dev/null 2>&1; then echo "  FAIL  a missing id was accepted"; failed=1; else echo "  pass  refuses a missing id"; fi

# go-live.sh must actually ask the policy: for the id it is told, and for an existing directory's.
golive="$(cd "$(dirname "$0")" && pwd)/go-live.sh"
if [[ "$(grep -c 'scripts/registry-id.sh" decide "\$env_name"' "$golive")" -ge 2 ]]; then
  echo "  pass  go-live.sh asks the id policy for the setting and for an existing directory"
else
  echo "  FAIL  go-live.sh no longer asks the id policy in both places"
  failed=1
fi
if grep -q 'else default_host=registry.bynk-lang.dev; default_id="bynk"; fi' "$golive"; then
  echo "  pass  go-live.sh defaults production's id to \`bynk\`"
else
  echo "  FAIL  go-live.sh doesn't default production's id to \`bynk\`"
  failed=1
fi

exit "$failed"
