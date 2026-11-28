# `stravin-dev/actions/upload-artifact`

Collects matching files deterministically, creates a `tar.zst` archive (with `tar.gz` fallback), computes archive and per-file SHA-256 digests, and uploads via the Stravin Run presigned multipart Artifacts API (`STRAVIN_RUNTIME_URL` + `STRAVIN_RUNTIME_TOKEN`).

## Inputs

| Input | Required | Default | Description |
| :--- | :--- | :--- | :--- |
| `name` | Yes | — | Artifact name unique within the run (`[A-Za-z0-9._-]{1,128}`). |
| `path` | Yes | — | File, directory, or newline-delimited glob patterns (`!` exclusions supported). |
| `if-no-files-found` | No | `warn` | Behavior on zero matched files: `warn`, `error`, or `ignore`. |
| `retention-days` | No | `90` | Days to retain artifact before garbage collection. |
| `compression-level` | No | `3` | Zstd compression level (`1`–`19`; `0` disables compression). |
| `include-hidden-files` | No | `false` | Include dotfiles and dot-directories. |
| `overwrite` | No | `false` | Replace an existing artifact with the same `name` in the current run. |

## Outputs

| Output | Description |
| :--- | :--- |
| `artifact-id` | Created `art_<ulid>` identifier. |
| `artifact-digest` | `sha256:<hex>` digest of the finalized archive. |
| `artifact-bytes` | Final compressed byte size stored. |

## Usage

### YAML (`.stravin/workflows/ci.yml`)

```yaml
steps:
  - name: Upload build artifacts
    uses: stravin-dev/actions/upload-artifact@v1
    with:
      name: linux-amd64-dist
      path: |
        dist/**
        !dist/**/*.tmp
      retention-days: '30'
```

### CUE (`.stravin/workflows/ci.cue`)

```cue
steps: [
	{
		name: "Upload build artifacts"
		uses: "stravin-dev/actions/upload-artifact@v1"
		with: {
			name: "linux-amd64-dist"
			path: #"""
				dist/**
				!dist/**/*.tmp
				"""#
			"retention-days": "30"
		}
	},
]
```
