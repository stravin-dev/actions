name: "Release"

on: {
	push: tags: ["v*"]
}

jobs: {
	build: {
		"runs-on": ["protected", "linux-amd64"]
		strategy: matrix: goarch: ["amd64", "arm64"]
		steps: [
			{
				name: "Check out tag"
				uses: "stravin-dev/actions/checkout@v1"
				with: {
					"fetch-depth": "0"
				}
			},
			{
				name: "Set up Go"
				uses: "stravin-dev/actions/setup-go@v1"
				with: {
					"go-version-file": "go.mod"
				}
			},
			{
				name: "Build static release binary"
				env: {
					TARGET_ARCH: "${{ matrix.goarch }}"
					RELEASE_REF: "${{ stravin.ref_name }}"
				}
				run: #"""
					mkdir -p dist
					CGO_ENABLED=0 GOOS=linux GOARCH="${TARGET_ARCH}" \
					  go build -trimpath -ldflags="-s -w -X main.version=${RELEASE_REF}" \
					  -o "dist/app-linux-${TARGET_ARCH}" ./...
					"""#
			},
			{
				name: "Upload release artifact"
				uses: "stravin-dev/actions/upload-artifact@v1"
				with: {
					name:             "release-linux-${{ matrix.goarch }}"
					path:             "dist/**"
					"retention-days": "90"
				}
			},
		]
	}

	publish: {
		needs: ["build"]
		"runs-on": ["protected", "linux-amd64"]
		steps: [
			{
				name: "Download release artifacts"
				uses: "stravin-dev/actions/download-artifact@v1"
				with: {
					pattern:          "release-linux-*"
					path:             "./release-dist"
					"merge-multiple": "true"
				}
			},
			{
				name: "Generate SHA-256 checksums"
				run: #"""
					cd release-dist
					sha256sum * > SHA256SUMS.txt
					cat SHA256SUMS.txt
					"""#
			},
		]
	}
}
