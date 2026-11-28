# `stravin-dev/actions/download-artifact`

Downloads build artifacts from the Stravin Run Artifacts API (`STRAVIN_RUNTIME_URL` + `STRAVIN_RUNTIME_TOKEN`), verifies archive and per-file SHA-256 digests, and safely extracts archives with path-traversal, symlink-escape, and special-file rejection.

## Inputs

| Input | Required | Default | Description |
| :--- | :--- | :--- | :--- |
| `name` | No | `""` | Exact artifact name to download. Omit to download all run artifacts. |
| `pattern` | No | `""` | Glob pattern matched against artifact names when `name` is omitted. |
| `path` | No | `.` | Destination directory for safe extraction. |
| `merge-multiple` | No | `false` | Extract multiple artifacts directly into `path` instead of `path/<artifact-name>/`. |
| `verify-digest` | No | `true` | Verify `archive_sha256` and per-file `sha256_manifest` during extraction. |

## Outputs

| Output | Description |
| :--- | :--- |
| `download-path` | Resolved absolute directory where artifacts were extracted. |
| `artifact-count` | Number of artifacts downloaded and verified. |

## Usage

### YAML (`.stravin/workflows/ci.yml`)

```yaml
steps:
  - name: Download build artifacts
    uses: stravin-dev/actions/download-artifact@v1
    with:
      name: linux-amd64-dist
      path: ./downloaded
```

### CUE (`.stravin/workflows/ci.cue`)

```cue
steps: [
	{
		name: "Download build artifacts"
		uses: "stravin-dev/actions/download-artifact@v1"
		with: {
			name: "linux-amd64-dist"
			path: "./downloaded"
		}
	},
]
```
