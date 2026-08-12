#!/usr/bin/env bash
set -euo pipefail

root_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
mode=${1:-all}
[[ "$mode" =~ ^(all|v1|v2)$ ]] || { printf 'usage: %s [all|v1|v2]\n' "$0" >&2; exit 2; }

"$root_dir/scripts/doctor.sh"

export REKOR_V1_VERSION
export REKOR_V2_VERSION
REKOR_V1_VERSION=$("$root_dir/scripts/resolve-version.sh" v1 "${REKOR_V1_VERSION:-}")
REKOR_V2_VERSION=$("$root_dir/scripts/resolve-version.sh" v2 "${REKOR_V2_VERSION:-}")
export VUS=${VUS:-20}
export DURATION=${DURATION:-60s}
export WARMUP=${WARMUP:-10s}
export PAYLOAD_BYTES=${PAYLOAD_BYTES:-128}
export K6_IMAGE=${K6_IMAGE:-grafana/k6:1.3.0}

run_id=${RUN_ID:-$(date -u +%Y%m%dT%H%M%SZ)}
run_dir="$root_dir/results/$run_id"
if [[ -e "$run_dir" ]]; then
  printf 'result directory already exists: %s (choose a different RUN_ID)\n' "$run_dir" >&2
  exit 2
fi
mkdir -p "$run_dir/logs"
ln -sfn "$run_id" "$root_dir/results/latest"

cleanup_version=''
cleanup() {
  if [[ -n "$cleanup_version" ]]; then
    "$root_dir/scripts/stack.sh" down "$cleanup_version"
  fi
}
trap cleanup EXIT INT TERM

run_k6() {
  local version=$1 port result_path phase
  if [[ "$version" == v1 ]]; then port=3000; else port=3003; fi
  result_path="/results/$version-summary.json"

  for phase in warmup benchmark; do
    printf '\nRunning %s %s phase\n' "$version" "$phase"
    if [[ ${K6_RUNTIME:-docker} == local ]] && command -v k6 >/dev/null 2>&1; then
      REKOR_VERSION="$version" REKOR_URL="http://localhost:$port" PHASE="$phase" \
        RESULT_PATH="$run_dir/$version-summary.json" VUS="$VUS" DURATION="$DURATION" \
        WARMUP="$WARMUP" PAYLOAD_BYTES="$PAYLOAD_BYTES" k6 run "$root_dir/benchmark/rekor.js" || return 1
    else
      docker pull "$K6_IMAGE" >/dev/null
      docker run --rm --user "$(id -u):$(id -g)" --add-host=host.docker.internal:host-gateway \
        -v "$root_dir/benchmark:/scripts:ro" -v "$run_dir:/results" \
        -e REKOR_VERSION="$version" -e REKOR_URL="http://host.docker.internal:$port" \
        -e PHASE="$phase" -e RESULT_PATH="$result_path" -e VUS="$VUS" -e DURATION="$DURATION" \
        -e WARMUP="$WARMUP" -e PAYLOAD_BYTES="$PAYLOAD_BYTES" \
        "$K6_IMAGE" run /scripts/rekor.js || return 1
    fi
  done
}

run_one() {
  local version=$1
  cleanup_version=$version
  if ! "$root_dir/scripts/stack.sh" up "$version"; then
    "$root_dir/scripts/stack.sh" logs "$version" >"$run_dir/logs/$version.log" 2>&1 || true
    "$root_dir/scripts/stack.sh" down "$version"
    cleanup_version=''
    return 1
  fi
  if ! run_k6 "$version"; then
    "$root_dir/scripts/stack.sh" logs "$version" >"$run_dir/logs/$version.log" 2>&1 || true
    "$root_dir/scripts/stack.sh" down "$version"
    cleanup_version=''
    return 1
  fi
  "$root_dir/scripts/stack.sh" logs "$version" >"$run_dir/logs/$version.log" 2>&1 || true
  "$root_dir/scripts/stack.sh" down "$version"
  cleanup_version=''
}

status=0
case "$mode" in
  all)
    run_one v1 || status=1
    run_one v2 || status=1
    ;;
  v1) run_one v1 || status=1 ;;
  v2) run_one v2 || status=1 ;;
esac
"$root_dir/scripts/report.py" metadata "$run_dir"
if [[ -f "$run_dir/v1-summary.json" || -f "$run_dir/v2-summary.json" ]]; then
  "$root_dir/scripts/report.py" render "$run_dir"
  printf '\nReport: %s\n' "$run_dir/report.md"
fi
exit "$status"
