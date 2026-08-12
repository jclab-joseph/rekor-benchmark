# Rekor v1 / v2 benchmark

Rekor v1과 Rekor v2의 실제 `hashedrekord` 쓰기 경로를 동일한 부하로 비교합니다. v1은 Trillian/MySQL 전체 스택을, v2는 공식 POSIX tile backend를 사용합니다. 각 측정은 빈 저장소에서 순차 실행되므로 두 버전이 CPU와 I/O를 동시에 경쟁하지 않습니다.

## Quick start

필수 도구는 Docker/Compose v2, `curl`, `openssl`, Python 3입니다. k6는 고정된 Docker image로 실행되므로 별도 설치할 필요가 없습니다.

```bash
make doctor
make benchmark
```

결과는 `results/<UTC timestamp>/`에 저장되고 `results/latest/report.md`에서 최신 비교 리포트를 볼 수 있습니다. raw k6 summary, 실행 환경 metadata, 각 서버 로그도 함께 보존됩니다.

부하를 변경하거나 특정 버전만 측정할 수 있습니다.

```bash
make benchmark VUS=50 DURATION=2m WARMUP=20s
make benchmark-v1 REKOR_V1_VERSION=v1.5.3
make benchmark-v2 REKOR_V2_VERSION=v2.3.0
```

주요 target은 `make help`로 확인합니다. 직접 서버를 확인하려면 `make up-v1`/`make down-v1`, `make up-v2`/`make down-v2`를 사용합니다.

## What is measured

- 두 API 모두 ECDSA P-256/SHA-256으로 서명한 고유한 128-byte artifact의 `hashedrekord`를 기록합니다.
- v1은 `/api/v1/log/entries`, v2는 `/api/v2/log/entries`에 유효한 실제 엔트리를 전송합니다.
- v2는 self-contained CI 실행을 위해 공식 POSIX backend를 사용하며 checkpoint interval은 upstream local compose와 같은 2초입니다. Witness는 구성하지 않습니다.
- warm-up은 통계에서 제외합니다. 측정 구간은 기본 20 VU, 60초입니다.
- HTTP 201만 성공으로 처리합니다. 고유 payload에서 409가 나오면 중복 생성 문제이므로 실패입니다.
- report에는 성공률, 성공 write throughput, avg 및 p50/p90/p95/p99 HTTP 지연시간이 포함됩니다.

`PAYLOAD_BYTES`는 원본 artifact 크기입니다. 두 hashedrekord API가 서버로 받는 값은 artifact 자체가 아니라 digest이므로, 이 값은 주로 load generator의 hashing/signing 비용에 영향을 줍니다. 리포트의 처리량은 k6 측정 구간(종료 시 진행 중인 요청의 graceful completion 포함)의 초당 성공 엔트리 수이며, 지연시간은 HTTP 요청 구간만 포함합니다.

## Reproducibility and interpretation

버전을 명시하지 않으면 실행할 때 GitHub의 `latest` stable release를 조회한 후 해당 tag를 image tag로 사용합니다. 따라서 daily schedule은 매 실행마다 새 release가 있는지 확인하고 실제 선택된 버전과 image digest를 리포트합니다. 필요하면 Make 변수로 특정 버전을 고정할 수 있습니다.

- Rekor v1: `ghcr.io/sigstore/rekor/rekor-server:<latest release tag>`
- Rekor v2: `ghcr.io/sigstore/rekor-tiles/posix:<latest release tag>`
- k6: `grafana/k6:1.3.0`

리포트에는 실제 pull된 image digest, CPU model, physical/logical core 수, memory, OS/kernel, architecture, Docker version, GitHub run 정보가 기록됩니다. v1과 v2의 저장 backend 자체가 다르므로 결과는 “완전한 로컬 배포 스택의 write 성능” 비교입니다. 서버 binary만의 순수 연산 성능으로 해석해서는 안 됩니다.

로컬 k6를 명시적으로 사용하려면 `K6_RUNTIME=local make benchmark`로 실행할 수 있습니다. 비교 가능한 장기 추세를 위해서는 동일 runner 유형, tag, VU, duration을 유지하는 것이 좋습니다.

## Daily GitHub Actions report

[`.github/workflows/daily-benchmark.yml`](.github/workflows/daily-benchmark.yml)은 매일 03:00 KST(18:00 UTC)에 실행됩니다. Scheduled run은 버전 입력을 비워 두므로 매일 v1/v2 최신 stable release를 자동 선택합니다. Workflow job summary에 Markdown 비교표와 실행 환경을 게시하고, raw summary/metadata/server log/report를 30일간 artifact로 업로드합니다. `workflow_dispatch`에서도 버전을 비우면 최신 버전을 사용하고, tag를 입력하면 해당 버전으로 고정합니다.

GitHub-hosted runner는 공유 가상 환경이므로 일별 값에 noise가 생길 수 있습니다. 회귀 판정에는 단일 실행보다 여러 날의 p95와 throughput 추세를 사용하는 편이 안전합니다.

## Upstream references

- [sigstore/rekor](https://github.com/sigstore/rekor) — Rekor v1
- [sigstore/rekor-tiles](https://github.com/sigstore/rekor-tiles) — Rekor v2 and its client/load-test examples
