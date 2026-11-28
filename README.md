# Stravin Standard Actions (`stravin-dev/actions`)

First-party standard actions and workflow templates for **Stravin Run** (`stravin-runner`), implemented to `stravin-dev/architecture` ADR-0005 (`docs/adr/0005-workflow-execution-and-runner-runtime.md`) and the Run Artifacts & Cache Interface (`docs/interfaces/run-artifacts-cache.md`).

## Runtime Policy

- **Zero Host Node.js Runtime (`using: node` is forbidden):** Every action in this repository executes using `using: composite` (with POSIX/bash scripts), digest-pinned `using: oci`, or `using: wasm`. `stravin-runner` never requires a host Node.js or .NET runtime.
- **File-Based Step Commands Only:** Actions emit outputs, environment updates, PATH additions, and post-step state exclusively via `STRAVIN_OUTPUT`, `STRAVIN_ENV`, `STRAVIN_PATH`, and `STRAVIN_STATE`.
- **Dual-Mode Wire Parity:** Artifact and cache actions communicate solely over `STRAVIN_RUNTIME_URL`, `STRAVIN_CACHE_URL`, and `STRAVIN_RUNTIME_TOKEN`, giving 1:1 parity across `stravin-runner local`, Docker Compose, and cloud S3-backed `stravin-run`.
- **Safe Expression Handling:** All action `run:` steps pass inputs through `env:` bindings rather than direct `${{ }}` shell interpolation.

## Standard Actions Catalog

| Directory | Reference | Runtime | Summary |
| :--- | :--- | :--- | :--- |
| [`checkout/`](checkout/README.md) | `stravin-dev/actions/checkout@v1` | `composite` | Protocol v2 exact-commit checkout, `traceparent` propagation, `safe.directory`, zero persisted credentials. |
| [`upload-artifact/`](upload-artifact/README.md) | `stravin-dev/actions/upload-artifact@v1` | `composite` | Deterministic `tar.zst` (or `tar.gz`) archiving, SHA-256 manifest, presigned multipart upload to `STRAVIN_RUNTIME_URL`. |
| [`download-artifact/`](download-artifact/README.md) | `stravin-dev/actions/download-artifact@v1` | `composite` | Presigned artifact download from `STRAVIN_RUNTIME_URL`, SHA-256 verification, hardened extraction. |
| [`cache/`](cache/README.md) | `stravin-dev/actions/cache@v1` | `composite` | Branch-scoped `tar.zst` cache restore (`main`) and save (`post`) via `STRAVIN_CACHE_URL` and `STRAVIN_STATE`. |
| [`setup-go/`](setup-go/README.md) | `stravin-dev/actions/setup-go@v1` | `composite` | Pinned Go installation with official SHA-256 verification and `STRAVIN_PATH` / `STRAVIN_ENV` exports. |
| [`setup-node/`](setup-node/README.md) | `stravin-dev/actions/setup-node@v1` | `composite` | On-demand pinned Node.js installation with `SHASUMS256.txt` verification and `npm`/`pnpm`/`yarn` setup. |
| [`setup-python/`](setup-python/README.md) | `stravin-dev/actions/setup-python@v1` | `composite` | Pinned Python toolchain selection/install (`STRAVIN_TOOL_CACHE` / `uv`) and `STRAVIN_PATH` export. |
| [`templates/`](templates/README.md) | `.stravin/workflows/*` | YAML + CUE | Starter workflows (`go-ci`, `node-ci`, `python-ci`, `oci-build`, `release`) in both `.yml` and `.cue`. |

## Quick Example (`.stravin/workflows/ci.yml`)

```yaml
name: CI

on:
  push:
    branches: [main]
  pull_request:

jobs:
  build:
    runs-on: [linux-amd64]
    steps:
      - uses: stravin-dev/actions/checkout@v1
      - uses: stravin-dev/actions/setup-go@v1
        with:
          go-version-file: go.mod
      - uses: stravin-dev/actions/cache@v1
        with:
          path: |
            ~/.cache/go-build
            ~/go/pkg/mod
          key: go-${{ runner.os }}-${{ hashFiles('**/go.sum') }}
      - run: go test -race ./...
```

## Validation

Run the full contract and local loopback test suite:

```bash
./scripts/validate.sh
```
