#!/usr/bin/env bash
# Seed the registry's bucket from a `bynk registry` directory (first-party
# registry track R1, #2334, decision C).
#
# The directory is built — and signed — offline with the `bynk registry`
# tooling (`init`, `delegate`, `add --key <delegate>`); this script only copies
# it. It carries no keys. Every file becomes an object keyed by its path
# relative to the directory, so the bucket mirrors the static layout exactly:
# `config.json`, `<org>/<package>`, `_/dl/sha256/<hex>`. Dot-directories (a
# `.git` checkout, say) are skipped.
#
# A directory holding a file under `_/catalogue/`, `_/served/` or `_/meta/` is
# refused: those are the service's own objects (the package catalogue's rows,
# its markers and its document, and the publish records), and nothing can seed
# one. A seeded package never passes through the service's `PackageIndex`, so it
# has no catalogue row until an operator runs the backfill, which this script
# says when it is done (`POST /_/operator/catalogue/backfill`, README,
# "Catalogue").
#
# A restore is the one exception: `--restore` also copies `_/meta/`, the publish
# records an export backs up (they are data, not derived, so a restore keeps the
# precise times and publishers they hold: each `PackageIndex` adopts its own on
# its first call). Use it only on a directory read from the registry's own
# backup, never on one anyone else supplied: an object under `_/meta/` is
# believed. `_/catalogue/` and `_/served/` stay refused.
#
#   seed.sh <registry-dir> --bucket <name>                       # a real bucket
#   seed.sh <registry-dir> --bucket <name> --local --persist-to <dir>
#                                                                # `bynk dev`'s local bucket
set -euo pipefail

usage() { echo "usage: seed.sh <registry-dir> --bucket <name> [--restore] [--local --persist-to <dir>]" >&2; exit 2; }

[[ $# -ge 1 ]] || usage
# Normalised to an absolute path, so `./reg/`, `reg` and `.` all key alike.
dir="$(cd "$1" 2>/dev/null && pwd)" || { echo "seed.sh: no directory \`$1\`" >&2; exit 1; }
shift
# Wrangler 4 writes `r2 object put` to local storage unless told otherwise, so
# a real bucket needs `--remote` said explicitly.
bucket=""; local_args=(); remote=1; restore=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --bucket) [[ $# -ge 2 ]] || usage; bucket="$2"; shift 2 ;;
    --restore) restore=1; shift ;;
    --local) local_args+=(--local); remote=0; shift ;;
    --persist-to) [[ $# -ge 2 ]] || usage; local_args+=(--persist-to "$2"); shift 2 ;;
    *) usage ;;
  esac
done
[[ -n "$bucket" ]] || usage
[[ $remote == 1 ]] && local_args+=(--remote)
[[ -f "$dir/config.json" ]] || { echo "seed.sh: \`$dir\` isn't a registry (no config.json)" >&2; exit 1; }

# `WRANGLER` may be a command with arguments (`npx -y wrangler@4`).
read -r -a wrangler <<< "${WRANGLER:-wrangler}"
# Refuse before writing anything, so a refused directory leaves the bucket as it was.
while IFS= read -r -d '' file; do
  key="${file#"$dir"/}"
  case "$key" in
    _/meta/*)
      if [[ $restore != 1 ]]; then
        echo "seed.sh: \`$key\` is the service's own object (a publish record): a seed carries only config.json, packages and _/dl/, and nothing can seed a record (a restore of the registry's own backup can: --restore)" >&2
        exit 1
      fi ;;
    _/catalogue/*|_/served/*)
      echo "seed.sh: \`$key\` is the service's own object (the catalogue's): a seed carries only config.json, packages and _/dl/, and nothing can seed a row, a marker or a document" >&2
      exit 1 ;;
  esac
done < <(find "$dir" -mindepth 1 -name '.*' -prune -o -type f -print0 | sort -z)
count=0
put() { # put <key>
  "${wrangler[@]}" r2 object put "$bucket/$1" --file "$dir/$1" "${local_args[@]}" >/dev/null
  count=$((count + 1))
}
while IFS= read -r -d '' file; do
  key="${file#"$dir"/}"
  [[ "$key" == config.json ]] || put "$key"
done < <(find "$dir" -mindepth 1 -name '.*' -prune -o -type f -print0 | sort -z)
# Last, so it never points clients at an archive that isn't stored yet.
put config.json
[[ $count -gt 0 ]] || { echo "seed.sh: \`$dir\` has no files to seed" >&2; exit 1; }
echo "seed.sh: seeded $count object(s) into \`$bucket\`"
echo "seed.sh: a seeded package has no catalogue row until the backfill runs: POST /_/operator/catalogue/backfill (README, \"Catalogue\")"
