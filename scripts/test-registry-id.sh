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
# The refusal names what the id belongs to, as a caller passes it.
refuses_with "the REGISTRY_ID setting" production bynk-lang "the REGISTRY_ID setting"
refuses_with "mv ~/.bynk-registry/production" production bynk-lang x
refuses_with "re-signing every line" production bynk-lang x
refuses_with "only production may use it" staging bynk x
# An existing registry directory keeps the id it was made with: `check-dir` reads it from the
# directory's config.json, so a stale production directory made with `bynk-lang` is refused
# whatever any setting says.
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
dir_with() { # dir_with <name> <config.json text>: a registry directory, with just a config.json
  mkdir -p "$tmp/$1"
  printf '%s' "$2" >"$tmp/$1/config.json"
}
dir_accepts() { # dir_accepts <env> <dir name>
  if "$policy" check-dir "$1" "$tmp/$2" >/dev/null 2>&1; then
    echo "  pass  check-dir accepts $1 $2"
  else
    echo "  FAIL  check-dir accepts $1 $2: it was refused"
    failed=1
  fi
}
dir_refuses() { # dir_refuses <text> <env> <dir name>: refused, and the refusal contains <text>
  local text="$1" err
  if err="$("$policy" check-dir "$2" "$tmp/$3" 2>&1 >/dev/null)"; then
    echo "  FAIL  check-dir refuses $2 $3: it was accepted"
    failed=1
  elif [[ "$err" != *"$text"* ]]; then
    echo "  FAIL  check-dir refuses $2 $3: the refusal doesn't say \`$text\`: $err"
    failed=1
  else
    echo "  pass  check-dir refuses $2 $3 (says \`$text\`)"
  fi
}
dir_with first_party '{"protocol":1,"id":"bynk","api":"_/api"}'
dir_with stale_production '{"protocol":1,"id":"bynk-lang","api":"_/api"}'
dir_with staging_ok '{"protocol":1,"id":"bynk-lang-staging","api":"_/api"}'
dir_with no_id '{"protocol":1,"api":"_/api"}'
dir_with not_json 'not json'
mkdir -p "$tmp/no_config"
dir_accepts production first_party
dir_accepts staging staging_ok
dir_refuses "the existing registry directory $tmp/stale_production's id is \`bynk-lang\`" production stale_production
dir_refuses "mv ~/.bynk-registry/production" production stale_production
dir_refuses "the existing registry directory $tmp/first_party's id is \`bynk\`" staging first_party
dir_refuses "production's id must be \`bynk\`" production staging_ok
dir_refuses "has no readable \`id\`" production no_id
dir_refuses "has no readable \`id\`" production not_json
dir_refuses "has no readable \`id\`" production no_config

# Anything else is a usage error, not a pass.
if "$policy" decide qa bynk >/dev/null 2>&1; then echo "  FAIL  an unknown environment was accepted"; failed=1; else echo "  pass  refuses an unknown environment"; fi
if "$policy" decide production >/dev/null 2>&1; then echo "  FAIL  a missing id was accepted"; failed=1; else echo "  pass  refuses a missing id"; fi
if "$policy" check-dir production >/dev/null 2>&1; then echo "  FAIL  a missing directory argument was accepted"; failed=1; else echo "  pass  refuses a missing directory argument"; fi

# go-live.sh must actually ask the policy: for the id it is told, and for an existing directory's.
golive="$(cd "$(dirname "$0")" && pwd)/go-live.sh"
if grep -Eq 'registry-id\.sh" decide "\$env_name"' "$golive" && grep -Eq 'registry-id\.sh" check-dir "\$env_name"' "$golive"; then
  echo "  pass  go-live.sh asks the id policy for the setting and for an existing directory"
else
  echo "  FAIL  go-live.sh no longer asks the id policy in both places"
  failed=1
fi
if grep -Eq '^else .*default_id="bynk"; fi$' "$golive"; then
  echo "  pass  go-live.sh defaults production's id to \`bynk\`"
else
  echo "  FAIL  go-live.sh doesn't default production's id to \`bynk\`"
  failed=1
fi

exit "$failed"
