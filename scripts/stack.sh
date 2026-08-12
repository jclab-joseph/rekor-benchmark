#!/usr/bin/env bash
set -euo pipefail

root_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
action=${1:-}
version=${2:-}
compose=(docker compose --project-directory "$root_dir" -f "$root_dir/compose.yaml")

if [[ ! "$action" =~ ^(up|down|logs)$ ]] || [[ ! "$version" =~ ^(v1|v2|all)$ ]]; then
  printf 'usage: %s <up|down|logs> <v1|v2|all>\n' "$0" >&2
  exit 2
fi

project() {
  printf 'rekor-benchmark-%s' "$1"
}

down_one() {
  local target=$1
  "${compose[@]}" -p "$(project "$target")" --profile "$target" down --volumes --remove-orphans >/dev/null 2>&1 || true
}

if [[ "$action" == down ]]; then
  if [[ "$version" == all ]]; then down_one v1; down_one v2; else down_one "$version"; fi
  exit 0
fi

if [[ "$action" == logs ]]; then
  [[ "$version" != all ]] || { printf 'logs requires v1 or v2\n' >&2; exit 2; }
  "${compose[@]}" -p "$(project "$version")" --profile "$version" logs --no-color
  exit 0
fi

[[ "$version" != all ]] || { printf 'up requires v1 or v2\n' >&2; exit 2; }
down_one "$version"

if [[ "$version" == v1 ]]; then
  export REKOR_V1_VERSION
  REKOR_V1_VERSION=$("$root_dir/scripts/resolve-version.sh" v1 "${REKOR_V1_VERSION:-}")
else
  export REKOR_V2_VERSION
  REKOR_V2_VERSION=$("$root_dir/scripts/resolve-version.sh" v2 "${REKOR_V2_VERSION:-}")
fi

if [[ "$version" == v2 ]]; then
  state_dir="$root_dir/.benchmark/state/v2"
  mkdir -p "$state_dir"
  openssl genpkey -algorithm ED25519 -out "$state_dir/signing-key.pem" >/dev/null 2>&1
  chmod 0644 "$state_dir/signing-key.pem"
fi

"${compose[@]}" -p "$(project "$version")" --profile "$version" pull
"${compose[@]}" -p "$(project "$version")" --profile "$version" up -d

if [[ "$version" == v1 ]]; then
  health_url=http://localhost:3000/ping
else
  health_url=http://localhost:3003/healthz
fi

printf 'Waiting for %s (%s)' "$version" "$health_url"
for _ in $(seq 1 120); do
  if curl --fail --silent --max-time 2 "$health_url" >/dev/null 2>&1; then
    printf ' ready\n'
    exit 0
  fi
  printf '.'
  sleep 2
done
printf ' failed\n' >&2
"${compose[@]}" -p "$(project "$version")" --profile "$version" logs --no-color >&2
exit 1
