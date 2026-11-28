name: "Node CI"

on: {
	push: branches: ["main"]
	pull_request: {}
	merge_group: {}
}

jobs: {
	test: {
		"runs-on": ["linux-amd64"]
		steps: [
			{
				name: "Check out repository"
				uses: "stravin-dev/actions/checkout@v1"
			},
			{
				name: "Set up Node.js"
				uses: "stravin-dev/actions/setup-node@v1"
				with: {
					"node-version":    "22"
					"package-manager": "pnpm"
				}
			},
			{
				name: "Cache pnpm store"
				uses: "stravin-dev/actions/cache@v1"
				with: {
					path: "~/.local/share/pnpm/store"
					key:  "pnpm-${{ runner.os }}-${{ hashFiles('**/pnpm-lock.yaml') }}"
					"restore-keys": #"""
						pnpm-${{ runner.os }}-
						"""#
				}
			},
			{
				name: "Install and test"
				run: #"""
					pnpm install --frozen-lockfile
					pnpm test
					"""#
			},
		]
	}
}
