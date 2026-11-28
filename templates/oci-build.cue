name: "OCI Build"

on: {
	push: branches: ["main"]
	pull_request: {}
}

jobs: {
	"build-image": {
		"runs-on": ["linux-amd64"]
		steps: [
			{
				name: "Check out repository"
				uses: "stravin-dev/actions/checkout@v1"
			},
			{
				name: "Build OCI image archive"
				env: {
					IMAGE_TAG: "${{ stravin.sha }}"
				}
				run: #"""
					mkdir -p dist
					docker buildx build \
					  --platform linux/amd64 \
					  --tag "app:${IMAGE_TAG}" \
					  --output "type=oci,dest=dist/image.tar" \
					  .
					"""#
			},
			{
				name: "Upload OCI archive artifact"
				uses: "stravin-dev/actions/upload-artifact@v1"
				with: {
					name:             "oci-image-amd64"
					path:             "dist/image.tar"
					"retention-days": "7"
				}
			},
		]
	}
}
