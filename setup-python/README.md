# `stravin-dev/actions/setup-python`

Installs or selects a pinned Python toolchain (from `STRAVIN_TOOL_CACHE`, matching system Python, or `uv python install`), configures pip/uv cache directories, and exports `PATH` via `STRAVIN_PATH`.

## Inputs

| Input | Required | Default | Description |
| :--- | :--- | :--- | :--- |
| `python-version` | No | `""` | Exact or minor Python version (e.g., `3.13.2` or `3.13`). |
| `python-version-file` | No | `""` | Path to `.python-version`, `.tool-versions`, or `pyproject.toml`. |
| `cache` | No | `true` | Export `PIP_CACHE_DIR` and `UV_CACHE_DIR` via `STRAVIN_ENV`. |
| `architecture` | No | `""` | Target CPU architecture (`x86_64` or `aarch64`). |

## Outputs

| Output | Description |
| :--- | :--- |
| `python-version` | Resolved Python version configured. |
| `python-path` | Resolved `python3` executable path. |

## Usage

### YAML (`.stravin/workflows/ci.yml`)

```yaml
steps:
  - name: Set up Python
    uses: stravin-dev/actions/setup-python@v1
    with:
      python-version: '3.13'
```

### CUE (`.stravin/workflows/ci.cue`)

```cue
steps: [
	{
		name: "Set up Python"
		uses: "stravin-dev/actions/setup-python@v1"
		with: {
			"python-version": "3.13"
		}
	},
]
```
