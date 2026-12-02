#!/usr/bin/env bash
# The registry id each environment may have (R6.2, bynk-lang/bynk#2413).
#
#   scripts/registry-id.sh decide <staging|production> <id> [<what the id belongs to>]
#
# The first-party registry's id is `bynk`. The client pins that registry and
# expects its `config.json` to say `"id": "bynk"`, and it refuses id `bynk`
# from any other registry. So production's id is exactly `bynk`, and staging's
# is anything else. The id is bound into every signed line and fixed when the
# registry is created (`bynk registry init --id`), so a wrong one can't be
# edited away later: it means a new root key and every line re-signed.
#
# Exits 0 when the id is allowed. Otherwise it says why on stderr and exits 1.
set -euo pipefail

usage() {
  echo "usage: $0 decide <staging|production> <id> [<what>]" >&2
  exit 2
}

[[ $# -ge 3 && "$1" == decide ]] || usage
env_name="$2"
id="$3"
what="${4:-the registry id}"

refuse() {
  printf '%s\n' "registry-id: $*" >&2
  exit 1
}

case "$env_name" in
  production)
    [[ "$id" == bynk ]] || refuse "$what is \`$id\`, but production's id must be \`bynk\`: the client pins the first-party registry and expects \"id\": \"bynk\" in its config.json, and refuses any other id. The id is bound into every signed line and the root key, so it can't be edited in place. If nothing has been deployed or signed under it yet, move the old state aside (for example \`mv ~/.bynk-registry/production ~/.bynk-registry/production.old\`), fix any REGISTRY_ID line in the settings file, and run again. If a production bucket already holds data signed under it, stop: a new id means a new root key and re-signing every line, which is the maintainer's decision."
    ;;
  staging)
    [[ "$id" != bynk ]] || refuse "$what is \`bynk\` for staging, but \`bynk\` is the first-party registry's id and only production may use it: the client refuses id \`bynk\` from any registry other than the pinned one. Use a different id, such as \`bynk-lang-staging\`."
    ;;
  *)
    usage
    ;;
esac
