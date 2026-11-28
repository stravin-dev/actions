# `stravin-dev/actions/cache`

Branch-scoped build cache restore and save using `tar.zst` archives (with `tar.gz` fallback) over the Stravin Run Cache API (`STRAVIN_CACHE_URL` + `STRAVIN_RUNTIME_TOKEN`). Coordinates `main` restore (`scripts/restore.sh`) and `post` save (`scripts/save.sh`) via `STRAVIN_STATE`.

## Inputs

| Input | Required | Default | Description |
| :--- | :--- | :--- | :--- |
| `path` | Yes | — | Directories or files (newline-delimited) to cache and restore. |
| `key` | Yes | — | Exact primary cache key (max 512 bytes; commas forbidden). |
| `restore-keys` | No | `""` | Ordered fallback key prefixes evaluated when `key` misses. |
| `lookup-only` | No | `false` | Check cache existence without downloading or saving. |
| `fail-on-cache-miss` | No | `false` | Fail the step if neither `key` nor `restore-keys` hits. |
| `compression-level` | No | `3` | Zstd compression level (`1`–`19`). |

## Outputs

| Output | Description |
| :--- | :--- |
| `cache-hit` | `"true"` on exact `key` match; `"false"` on restore-key match or miss. |
| `cache-matched-key` | Exact key of the restored cache entry (empty string on miss). |

## Usage

### YAML (`.stravin/workflows/ci.yml`)

```yaml
steps:
  - name: Cache Go build and module cache
    id: go-cache
    uses: stravin-dev/actions/cache@v1
    with:
      path: |
        ~/.cache/go-build
        ~/go/pkg/mod
      key: go-${{ runner.os }}-${{ hashFiles('**/go.sum') }}
      restore-keys: |
        go-${{ runner.os }}-
```

### CUE (`.stravin/workflows/ci.cue`)

```cue
steps: [
	{
		name: "Cache Go build and module cache"
		id:   "go-cache"
		uses: "stravin-dev/actions/cache@v1"
		with: {
			path: #"""
				~/.cache/go-build
				~/go/pkg/mod
				"""#
			key: "go-${{ runner.os }}-${{ hashFiles('**/go.sum') }}"
			"restore-keys": #"""
				go-${{ runner.os }}-
				"""#
		}
	},
]
```
