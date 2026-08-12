#!/usr/bin/env bash
set -euo pipefail

root_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[[ "$root_dir" != / && -f "$root_dir/Makefile" && -f "$root_dir/compose.yaml" ]] || {
  printf 'refusing to clean an unvalidated project root: %s\n' "$root_dir" >&2
  exit 1
}

"$root_dir/scripts/stack.sh" down all
for generated_dir in "$root_dir/results" "$root_dir/.benchmark"; do
  if [[ -d "$generated_dir" ]]; then
    # The benchmark containers run with their upstream users, so generated
    # storage may not be removable by the host user. Remove only the validated,
    # explicitly mounted generated directory from a short-lived root container.
    docker run --rm -v "$generated_dir:/target" busybox:1.37.0 \
      sh -c 'find /target -mindepth 1 -delete' >/dev/null
    rmdir "$generated_dir"
  elif [[ -e "$generated_dir" ]]; then
    printf 'refusing to remove non-directory path: %s\n' "$generated_dir" >&2
    exit 1
  fi
done
