# `stravin-dev/actions/setup-go`

Installs and selects a pinned Go toolchain with official SHA-256 verification, caches it under `STRAVIN_TOOL_CACHE`, and exports `GOROOT`, `GOPATH`, and `PATH` via `STRAVIN_ENV` and `STRAVIN_PATH`.

## Inputs

| Input | Required | Default | Description |
| :--- | :--- | :--- | :--- |
| `go-version` | No | `""` | Exact or minor Go version (e.g., `1.24.2` or `1.24`). |
| `go-version-file` | No | `""` | Path to `go.mod`, `go.work`, `.tool-versions`, or `.go-version`. |
| `cache` | No | `true` | Export `GOCACHE` and `GOMODCACHE` via `STRAVIN_ENV`. |
| `architecture` | No | `""` | Target CPU architecture (`amd64` or `arm64`). |

## Outputs

| Output | Description |
| :--- | :--- |
| `go-version` | Resolved Go version installed. |
| `goroot` | Resolved `GOROOT` directory path. |

## Usage

### YAML (`.stravin/workflows/ci.yml`)

```yaml
steps:
  - name: Set up Go
    uses: stravin-dev/actions/setup-go@v1
    with:
      go-version-file: go.mod
```

### CUE (`.stravin/workflows/ci.cue`)

```cue
steps: [
	{
		name: "Set up Go"
		uses: "stravin-dev/actions/setup-go@v1"
		with: {
			"go-version-file": "go.mod"
		}
	},
]
```
