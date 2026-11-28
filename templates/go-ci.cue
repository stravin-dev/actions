name: "Go CI"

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
				name: "Set up Go"
				uses: "stravin-dev/actions/setup-go@v1"
				with: {
					"go-version-file": "go.mod"
				}
			},
			{
				name: "Cache Go build and modules"
				uses: "stravin-dev/actions/cache@v1"
				with: {
					path: #"""
						~/.cache/go-build
						~/go/pkg/mod
						"""#
					key: "go-${{ runner.os }}-${{ runner.arch }}-${{ hashFiles('**/go.sum') }}"
					"restore-keys": #"""
						go-${{ runner.os }}-${{ runner.arch }}-
						"""#
				}
			},
			{
				name: "Run tests"
				run:  "go test -race ./..."
			},
		]
	}
}
