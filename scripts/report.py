#!/usr/bin/env python3
"""Collect reproducibility metadata and render k6 summaries as Markdown."""

from __future__ import annotations

import json
import os
import platform
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path


def command(*args: str) -> str:
    try:
        return subprocess.check_output(args, text=True, stderr=subprocess.DEVNULL).strip()
    except (OSError, subprocess.CalledProcessError):
        return "unknown"


def cpu_details() -> tuple[str, int | str]:
    model = platform.processor() or "unknown"
    physical: int | str = "unknown"
    cpuinfo = Path("/proc/cpuinfo")
    if cpuinfo.exists():
        text = cpuinfo.read_text(errors="replace")
        match = re.search(r"^model name\s*:\s*(.+)$", text, re.MULTILINE)
        if match:
            model = match.group(1).strip()
        packages = re.findall(r"^physical id\s*:\s*(\d+)$", text, re.MULTILINE)
        cores = re.findall(r"^core id\s*:\s*(\d+)$", text, re.MULTILINE)
        if packages and len(packages) == len(cores):
            physical = len(set(zip(packages, cores)))
    if physical == "unknown":
        lscpu = command("lscpu", "-p=CORE,SOCKET")
        pairs = {line for line in lscpu.splitlines() if line and not line.startswith("#")}
        if pairs:
            physical = len(pairs)
    return model, physical


def memory_gib() -> float | str:
    try:
        return round(os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES") / 1024**3, 2)
    except (ValueError, OSError, AttributeError):
        return "unknown"


def image_digest(image: str) -> str:
    raw = command("docker", "image", "inspect", image, "--format", "{{json .RepoDigests}}")
    try:
        digests = json.loads(raw)
        return digests[0].split("@", 1)[1] if digests else "unknown"
    except (json.JSONDecodeError, IndexError):
        return "unknown"


def collect_metadata(run_dir: Path) -> None:
    model, physical = cpu_details()
    v1_version = os.getenv("REKOR_V1_VERSION") or "unknown"
    v2_version = os.getenv("REKOR_V2_VERSION") or "unknown"
    v1_image = f"ghcr.io/sigstore/rekor/rekor-server:{v1_version}"
    v2_image = f"ghcr.io/sigstore/rekor-tiles/posix:{v2_version}"
    data = {
        "timestamp_utc": datetime.now(timezone.utc).isoformat(),
        "versions": {
            "v1": {"version": v1_version, "image": v1_image, "digest": image_digest(v1_image)},
            "v2": {"version": v2_version, "image": v2_image, "digest": image_digest(v2_image), "backend": "POSIX"},
            "k6": {"image": os.getenv("K6_IMAGE", "grafana/k6:1.3.0")},
        },
        "benchmark": {
            "virtual_users": int(os.getenv("VUS", "20")),
            "duration": os.getenv("DURATION", "60s"),
            "warmup": os.getenv("WARMUP", "10s"),
            "artifact_bytes": int(os.getenv("PAYLOAD_BYTES", "128")),
            "entry_type": "hashedrekord",
            "signature": "ECDSA P-256 / SHA-256",
        },
        "environment": {
            "os": platform.platform(),
            "kernel": platform.release(),
            "architecture": platform.machine(),
            "cpu_model": model,
            "logical_cpus": os.cpu_count() or "unknown",
            "physical_cores": physical,
            "memory_gib": memory_gib(),
            "docker": command("docker", "version", "--format", "{{.Server.Version}}"),
            "runner_name": os.getenv("RUNNER_NAME", "local"),
            "runner_environment": os.getenv("RUNNER_ENVIRONMENT", "local"),
            "github_repository": os.getenv("GITHUB_REPOSITORY", "local"),
            "github_sha": os.getenv("GITHUB_SHA", command("git", "rev-parse", "HEAD")),
            "github_run_id": os.getenv("GITHUB_RUN_ID", "local"),
        },
    }
    run_dir.mkdir(parents=True, exist_ok=True)
    (run_dir / "metadata.json").write_text(json.dumps(data, indent=2) + "\n")


def metric(summary: dict, name: str, key: str, default: float = 0.0) -> float:
    return float(summary.get("metrics", {}).get(name, {}).get("values", {}).get(key, default))


def load_result(path: Path) -> dict | None:
    return json.loads(path.read_text()) if path.exists() else None


def fmt(value: float, digits: int = 2) -> str:
    return f"{value:,.{digits}f}"


def render(run_dir: Path) -> None:
    if run_dir.is_symlink():
        run_dir = run_dir.resolve()
    metadata_path = run_dir / "metadata.json"
    if not metadata_path.exists():
        raise SystemExit(f"metadata not found: {metadata_path}")
    meta = json.loads(metadata_path.read_text())
    results = {v: load_result(run_dir / f"{v}-summary.json") for v in ("v1", "v2")}
    available = [v for v, data in results.items() if data]
    if not available:
        raise SystemExit(f"no k6 summaries found under {run_dir}")

    lines = [
        "# Rekor v1 / v2 Benchmark Report",
        "",
        f"Generated: `{meta['timestamp_utc']}`",
        "",
        "## Result summary",
        "",
        "| Version | Image version | Backend | Requests | Success | Throughput (req/s) | Avg (ms) | p50 (ms) | p90 (ms) | p95 (ms) | p99 (ms) |",
        "|---|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for version in available:
        data = results[version] or {}
        requests = metric(data, "rekor_requests", "count")
        successes = metric(data, "rekor_successes", "count")
        success_rate = successes / requests * 100 if requests else 0
        throughput = metric(data, "rekor_successes", "rate")
        latency = lambda key: metric(data, "rekor_request_duration", key)  # noqa: E731
        backend = "Trillian/MySQL" if version == "v1" else meta["versions"]["v2"].get("backend", "POSIX")
        lines.append(
            f"| {version} | `{meta['versions'][version]['version']}` | {backend} | {int(requests):,} | "
            f"{success_rate:.2f}% | {fmt(throughput)} | {fmt(latency('avg'))} | {fmt(latency('med'))} | "
            f"{fmt(latency('p(90)'))} | {fmt(latency('p(95)'))} | {fmt(latency('p(99)'))} |"
        )

    benchmark = meta["benchmark"]
    env = meta["environment"]
    lines += [
        "",
        "## Benchmark configuration",
        "",
        f"- Workload: `{benchmark['entry_type']}` writes signed with `{benchmark['signature']}`",
        f"- Load: `{benchmark['virtual_users']}` virtual users for `{benchmark['duration']}` after `{benchmark['warmup']}` warm-up",
        f"- Source artifact size: `{benchmark['artifact_bytes']}` bytes (the APIs receive its digest)",
        "- Success criterion: HTTP 201; failed or duplicate writes are counted as failures",
        "- Execution: each stack starts from empty storage and runs sequentially on the same host",
        "",
        "## Versions",
        "",
    ]
    for version in ("v1", "v2"):
        item = meta["versions"][version]
        lines.append(f"- {version}: `{item['image']}` (`{item['digest']}`)")
    lines += [
        f"- Load generator: `{meta['versions']['k6']['image']}`",
        "",
        "## Environment",
        "",
        "| Item | Value |",
        "|---|---|",
        f"| Runner | `{env['runner_name']}` (`{env['runner_environment']}`) |",
        f"| OS / kernel | `{env['os']}` / `{env['kernel']}` |",
        f"| Architecture | `{env['architecture']}` |",
        f"| CPU | `{env['cpu_model']}` |",
        f"| CPU cores | `{env['physical_cores']}` physical / `{env['logical_cpus']}` logical |",
        f"| Memory | `{env['memory_gib']} GiB` |",
        f"| Docker | `{env['docker']}` |",
        f"| GitHub run | `{env['github_repository']}@{env['github_sha']}` (run `{env['github_run_id']}`) |",
        "",
        "> This compares complete local write stacks, not isolated server binaries. Backend architecture, checkpoint batching, runner contention, and Docker I/O all affect the result.",
        "",
    ]
    report = "\n".join(lines)
    (run_dir / "report.md").write_text(report)
    print(report)


def main() -> None:
    if len(sys.argv) != 3 or sys.argv[1] not in {"metadata", "render"}:
        raise SystemExit(f"usage: {sys.argv[0]} <metadata|render> <run-directory>")
    run_dir = Path(sys.argv[2])
    if sys.argv[1] == "metadata":
        collect_metadata(run_dir)
    else:
        render(run_dir)


if __name__ == "__main__":
    main()
