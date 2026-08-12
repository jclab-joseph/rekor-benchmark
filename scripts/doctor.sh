#!/usr/bin/env bash
set -euo pipefail

failed=0
for command in docker curl openssl python3; do
  if command -v "$command" >/dev/null 2>&1; then
    printf '[ok] %s\n' "$command"
  else
    printf '[missing] %s\n' "$command" >&2
    failed=1
  fi
done

if command -v docker >/dev/null 2>&1; then
  docker info >/dev/null 2>&1 || { printf '[error] Docker daemon is not available\n' >&2; failed=1; }
  docker compose version >/dev/null 2>&1 || { printf '[error] Docker Compose v2 is required\n' >&2; failed=1; }
fi

if ((failed)); then
  exit 1
fi
printf '[ok] prerequisites are ready\n'

