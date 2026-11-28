# `stravin-dev/actions/checkout`

Checks out a Git repository at an exact `commit_oid` (or ref) using Git Protocol v2, deterministic fetch flags, `traceparent` header propagation, `safe.directory` configuration, and zero persisted credentials in `.git/config`.

## Inputs

| Input | Required | Default | Description |
| :--- | :--- | :--- | :--- |
| `repository` | No | `${{ stravin.repository }}` | Repository in `<tenant>/<repo>` format or full URL. |
| `ref` | No | `${{ stravin.sha }}` | Exact commit OID, branch, or tag to check out. |
| `token` | No | `${{ stravin.token }}` | Scoped short-lived `git:read` token (`TTL <= 120s`). |
| `server-url` | No | `${{ stravin.server_url }}` | Base Stravin Git server URL. |
| `fetch-depth` | No | `1` | Commits to fetch (`0` fetches full history). |
| `submodules` | No | `false` | Submodule mode: `false`, `true`, or `recursive`. |
| `clean` | No | `true` | Clean untracked files before and after checkout. |
| `path` | No | `""` | Relative target directory under `STRAVIN_WORKSPACE`. |
| `bundle-uri` | No | `true` | Enable Protocol v2 `bundle-uri` bootstrap when authorized. |

## Outputs

| Output | Description |
| :--- | :--- |
| `ref` | The requested ref or commit OID. |
| `commit` | The resolved full commit SHA checked out in `HEAD`. |

## Usage

### YAML (`.stravin/workflows/ci.yml`)

```yaml
steps:
  - name: Check out repository
    uses: stravin-dev/actions/checkout@v1
    with:
      fetch-depth: '1'
      submodules: 'false'
```

### CUE (`.stravin/workflows/ci.cue`)

```cue
steps: [
	{
		name: "Check out repository"
		uses: "stravin-dev/actions/checkout@v1"
		with: {
			"fetch-depth": "1"
			submodules:    "false"
		}
	},
]
```
