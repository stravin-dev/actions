# `stravin-dev/actions/setup-node`

Installs a pinned Node.js toolchain on demand with `SHASUMS256.txt` checksum verification, optional `pnpm`/`yarn` enablement via Corepack, and `STRAVIN_PATH` export — without requiring Node.js in the base runner image.

## Inputs

| Input | Required | Default | Description |
| :--- | :--- | :--- | :--- |
| `node-version` | No | `""` | Exact or major Node.js version (e.g., `22.14.0` or `22`). |
| `node-version-file` | No | `""` | Path to `.nvmrc`, `.node-version`, `.tool-versions`, or `package.json`. |
| `package-manager` | No | `npm` | Package manager to configure (`npm`, `pnpm`, `yarn`). |
| `cache` | No | `true` | Export package manager cache directory via `STRAVIN_ENV`. |
| `architecture` | No | `""` | Target CPU architecture (`x64` or `arm64`). |

## Outputs

| Output | Description |
| :--- | :--- |
| `node-version` | Resolved Node.js version installed. |
| `node-path` | Resolved Node.js installation directory. |

## Usage

### YAML (`.stravin/workflows/ci.yml`)

```yaml
steps:
  - name: Set up Node.js
    uses: stravin-dev/actions/setup-node@v1
    with:
      node-version: '22'
      package-manager: pnpm
```

### CUE (`.stravin/workflows/ci.cue`)

```cue
steps: [
	{
		name: "Set up Node.js"
		uses: "stravin-dev/actions/setup-node@v1"
		with: {
			"node-version":    "22"
			"package-manager": "pnpm"
		}
	},
]
```
