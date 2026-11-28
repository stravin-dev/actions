name: "Python CI"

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
				name: "Set up Python"
				uses: "stravin-dev/actions/setup-python@v1"
				with: {
					"python-version": "3.13"
				}
			},
			{
				name: "Cache pip packages"
				uses: "stravin-dev/actions/cache@v1"
				with: {
					path: "~/.cache/pip"
					key:  "pip-${{ runner.os }}-${{ hashFiles('**/requirements*.txt', '**/pyproject.toml') }}"
					"restore-keys": #"""
						pip-${{ runner.os }}-
						"""#
				}
			},
			{
				name: "Install and test"
				run: #"""
					python3 -m pip install --upgrade pip
					python3 -m pip install -e ".[dev]"
					pytest
					"""#
			},
		]
	}
}
