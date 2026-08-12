#!/usr/bin/env bash
set -euo pipefail

version=${1:-}
requested=${2:-}
case "$version" in
  v1)
    repository=sigstore/rekor
    major=1
    ;;
  v2)
    repository=sigstore/rekor-tiles
    major=2
    ;;
  *)
    printf 'usage: %s <v1|v2> [version]\n' "$0" >&2
    exit 2
    ;;
esac

if [[ -n "$requested" ]]; then
  printf '%s\n' "$requested"
  exit 0
fi

headers=(-H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28')
if [[ -n ${GH_TOKEN:-} ]]; then
  headers+=(-H "Authorization: Bearer $GH_TOKEN")
fi

printf 'Resolving latest stable %s release from github.com/%s...\n' "$version" "$repository" >&2
response=$(curl --fail --silent --show-error --location --retry 3 \
  "${headers[@]}" "https://api.github.com/repos/$repository/releases?per_page=100")
resolved=$(printf '%s' "$response" | python3 -c '
import json
import re
import sys

major = int(sys.argv[1])
releases = json.load(sys.stdin)
pattern = re.compile(rf"^v{major}\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:\+[0-9A-Za-z.-]+)?$")
candidates = []
for release in releases:
    tag = release.get("tag_name", "")
    match = pattern.fullmatch(tag) if isinstance(tag, str) else None
    if match and not release.get("draft") and not release.get("prerelease"):
        candidates.append(((int(match[1]), int(match[2])), tag))
if not candidates:
    raise SystemExit(f"no stable v{major} release found in the first 100 GitHub releases")
print(max(candidates)[1])
' "$major")

printf 'Resolved %s to %s\n' "$version" "$resolved" >&2
printf '%s\n' "$resolved"
