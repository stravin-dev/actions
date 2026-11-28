# `stravin-dev/actions/templates`

Reusable `.stravin/workflows/` starter templates in both YAML 1.2 (`.yml`) and native CUE (`.cue`) formats, compiled against the canonical Stravin `#Workflow` schema (ADR-0005).

## Available Templates

| Template | YAML | CUE | Purpose |
| :--- | :--- | :--- | :--- |
| Go CI | `go-ci.yml` | `go-ci.cue` | Checkout, `setup-go`, Go module/build caching, `go test -race ./...`. |
| Node CI | `node-ci.yml` | `node-ci.cue` | Checkout, `setup-node` (`pnpm`), store caching, frozen install & test. |
| Python CI | `python-ci.yml` | `python-ci.cue` | Checkout, `setup-python`, pip caching, `pytest`. |
| OCI Build | `oci-build.yml` | `oci-build.cue` | Checkout, OCI image archive build, `upload-artifact`. |
| Release | `release.yml` | `release.cue` | Matrix static Go build (`amd64`/`arm64`), `upload-artifact`, `download-artifact`, SHA-256 checksums. |

## Usage

Copy any template into your repository's `.stravin/workflows/` directory:

```bash
mkdir -p .stravin/workflows
cp templates/go-ci.yml .stravin/workflows/ci.yml
```

Or use the native CUE variant:

```bash
mkdir -p .stravin/workflows
cp templates/go-ci.cue .stravin/workflows/ci.cue
```

### Authoring Rules (ADR-0005)

- **1-File = 1-Workflow Isolation:** Each file under `.stravin/workflows/` (`*.yml`, `*.yaml`, `*.cue`) compiles independently into its own `WorkflowSpec`.
- **Untrusted Context Guardrail:** Always bind event/ref values through `env:` and reference them as quoted shell variables (`"$RELEASE_REF"`) rather than interpolating `${{ }}` directly in `run:` scripts.
- **Zero Host Node.js Runtime:** All templates exclusively reference `stravin-dev/actions/*` composite/OCI/Wasm actions.
