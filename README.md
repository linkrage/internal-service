# Internal Service (Rust) - Helm-based GitOps-Friendly Deployment

![Demo](demo.gif)


## TL;DR (Most Developers)

- Show help: `make`

- Quick start:
  - Dev: `make dev`   (build debug image, ensure cluster, deploy dev)
  - Prod: `make prod` (build release image, ensure cluster, deploy prod; scales dev to 0)
  - Both commands auto port-forward to `http://localhost:8080`
  - Stop cluster (and stop port-forward): `make stop`

Image settings (change these to your repo/tag):
- Edit in the Makefile variables or override per run:
  - `IMAGE_REPO` (default: `your-dockerhub-username/internal-service`)
  - `IMAGE_TAG`  (default: `latest` for release)
  - `DEV_IMAGE_TAG` (default: `dev` for debug)
  - `IMAGE_HUB`  (default: `docker.io`)
- Helm chart defaults are in `internal-service/values.yaml` but Makefile targets override them at install time.
- Pass extra Helm flags via `HELM_OPTS` (e.g., `-f custom.yaml`, `--set key=val`, or `--set-json`)

Use a local .env file (recommended):
- Copy `.env.example` to `.env` and edit values. The Makefile loads `.env` automatically.

Examples with HELM_OPTS

```bash
make dev HELM_OPTS="-f my-dev-values.yaml"
# Helm >= 3.13 supports --set-json
make dev HELM_OPTS='--set-json env=[{"name":"DEBUG","value":"true"}]'
make prod HELM_OPTS='--set resources.requests.cpu=300m,resources.requests.memory=128Mi,resources.limits.cpu=600m,resources.limits.memory=256Mi'
```

## Prerequisites

- Docker Desktop/Engine: https://www.docker.com/get-started
- Or Podman (optional): https://podman.io/
- kind (Kubernetes-in-Docker): https://kind.sigs.k8s.io/
- kubectl (Kubernetes CLI): https://kubernetes.io/docs/tasks/tools/
- Helm 3: https://helm.sh/docs/intro/install/
- Optional (bonus GitOps): kustomize https://kubectl.docs.kubernetes.io/installation/kustomize/

Podman users
- Using Make: just pass `CE=podman` (e.g., `make dev CE=podman`). The Makefile automatically sets `KIND_EXPERIMENTAL_PROVIDER=podman` for kind.


Simple Rust web app that serves all environment variables as JSON on `/` (port `8080`). Includes Dockerfile, Helm chart (`internal-service`), HorizontalPodAutoscaler, pod anti-affinity, secure defaults, and optional GitOps manifests (Kustomize overlays for dev/prod).

## Build and test locally

Replace `your-dockerhub-username` with your Docker Hub username.

```bash
docker build -t your-dockerhub-username/internal-service:latest .
docker run -p 8080:8080 your-dockerhub-username/internal-service:latest
# Test
curl localhost:8080 | jq .
```

Optional: Debug build (with symbols)

```bash
# Build with dev profile (keeps debug symbols, no strip)
docker build --build-arg PROFILE=dev -t your-dockerhub-username/internal-service:dev .
docker run -p 8080:8080 your-dockerhub-username/internal-service:dev
```

Build profiles

- release (default): optimized build, binary is stripped in the image for smaller size.
- dev: debug-friendly build, keeps symbols, no stripping; use tag `:dev` and set `--set image.tag=dev` when installing via Helm if you load this image into kind.

## Push to Docker Hub

```bash
docker login
docker push your-dockerhub-username/internal-service:latest
# Optional: push debug image too
docker push your-dockerhub-username/internal-service:dev
```

### Publish a multi-arch image (amd64 + arm64)

Why: Ensure laptops/servers pull a native image (no qemu).

- Docker (Buildx):
  ```bash
  docker buildx create --use
  docker buildx build \
    --platform linux/amd64,linux/arm64 \
    -t your-dockerhub-username/internal-service:latest \
    --push .
  ```

- Podman (manifests):
  ```bash
  podman login docker.io
  podman manifest create docker.io/your-dockerhub-username/internal-service:latest

  # Build both architectures into the manifest
  podman build --arch amd64 \
    --manifest docker.io/your-dockerhub-username/internal-service:latest \
    -t docker.io/your-dockerhub-username/internal-service:amd64 .

  podman build --arch arm64 \
    --manifest docker.io/your-dockerhub-username/internal-service:latest \
    -t docker.io/your-dockerhub-username/internal-service:arm64 .

  # Push the multi-arch manifest to Docker Hub
  podman manifest push --all \
    docker.io/your-dockerhub-username/internal-service:latest \
    docker://docker.io/your-dockerhub-username/internal-service:latest
  ```

After pushing, Docker Hub should list linux/amd64 and linux/arm64 under Supported platforms.

## Helm Chart: `internal-service`

- Replica count default: 3
- Image fields: `hub`, `image`, `tag`, `pullPolicy`
- `prod` flag injected as env: `PROD=true|false`
- `env` list merged into container env
- Pod `securityContext`: `runAsNonRoot: true`, `runAsUser: 1000`
- Container `securityContext`: `readOnlyRootFilesystem: true`
- Pod anti-affinity to spread replicas across nodes
- HPA (autoscaling/v2) targeting 80% CPU, min 3, max 10

Configuration via Makefile
- The Makefile passes image settings and `prod` flag to Helm on install/upgrade.
- Change defaults in `Makefile` or override at runtime, for example:
  - `make dev IMAGE_REPO=myuser/internal-service DEV_IMAGE_TAG=dev`
  - `make prod IMAGE_REPO=myuser/internal-service IMAGE_TAG=1.2.3`
  - `make dev CE=podman` (use Podman engine)

### Values excerpt (see `internal-service/values.yaml`)

```yaml
replicaCount: 3

image:
  hub: docker.io
  image: your-dockerhub-username/internal-service
  tag: latest
  pullPolicy: IfNotPresent

prod: false

env: []

resources:
  limits:
    cpu: 500m
    memory: 256Mi
  requests:
    cpu: 200m
    memory: 128Mi
```

## Run on kind (via Make or commands)

Install kind and Helm if needed (your system already has them installed):

```bash
go install sigs.k8s.io/kind@latest
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
```

Create a multi-node cluster (needed because pod anti-affinity is required):

```bash
kind create cluster --name=internal-services --config=kind-config.yaml
```

Load the locally built image into kind (so you don’t need to push yet):

```bash
# Ensure the tag matches the chart image (has docker.io prefix)
docker tag your-dockerhub-username/internal-service:latest \
  docker.io/your-dockerhub-username/internal-service:latest

# Load into kind so nodes can pull it without a registry
kind load docker-image docker.io/your-dockerhub-username/internal-service:latest --name=internal-services
```

For a debug image, load the `:dev` tag instead:

```bash
docker tag your-dockerhub-username/internal-service:dev docker.io/your-dockerhub-username/internal-service:dev
kind load docker-image docker.io/your-dockerhub-username/internal-service:dev --name=internal-services
```

Deploy chart (dev):

```bash
helm install internal-service-dev ./internal-service --set prod=false
# or
helm install internal-service-dev ./internal-service -f internal-service/values-dev.yaml
# If you built a debug image with tag :dev, add:
#   --set image.tag=dev
```

Deploy chart (prod):

```bash
helm install internal-service-prod ./internal-service --set prod=true
# or
helm install internal-service-prod ./internal-service -f internal-service/values-prod.yaml
# If you built a debug image with tag :dev, add:
#   --set image.tag=dev
```

Verify locally (port-forward auto-starts):

```bash
kubectl get pods -l app.kubernetes.io/name=internal-service
curl -s localhost:8080 | jq .
curl -s localhost:8080 | jq -r .PROD   # expect "false" for dev, "true" for prod
```

Manual port-forward (only if not using Make):

```bash
kubectl port-forward svc/internal-service-dev 8080:8080
```

### Troubleshooting

- ImagePullBackOff: Make sure you tagged with the docker.io prefix and loaded into kind as shown above (using docker or podman as appropriate). Then run `kubectl rollout restart deploy/internal-service-dev` and wait for readiness.
- Pending pods (prod): Pod anti-affinity is required; with 3 workers, dev uses all nodes. Scale dev to 0 (then install prod), or create a larger kind cluster.

### Using Podman instead of Docker

If your environment uses Podman:

```bash
# For manual commands (not using Make), set provider once per shell
export KIND_EXPERIMENTAL_PROVIDER=podman
podman tag your-dockerhub-username/internal-service:latest \
  docker.io/your-dockerhub-username/internal-service:latest
kind load docker-image docker.io/your-dockerhub-username/internal-service:latest --name=internal-services
```

If using Make, no need to export; simply run with `CE=podman`, for example:

```bash
make dev CE=podman
```

## Bonus: GitOps + Kustomize

Directory structure:

```
gitops/
  base/
    kustomization.yaml
    all.yaml   # output of `helm template`
  overlays/
    dev/
      kustomization.yaml
      patch-env.yaml
    prod/
      kustomization.yaml
      patch-env.yaml
```

Generate manifests (commit this file for GitOps):

```bash
helm template internal-service ./internal-service > gitops/base/all.yaml
```

Tip: For immutable GitOps, prefer pinning `image.tag` to an image digest (e.g., `sha256:...`) instead of `latest` in the values used to render `gitops/base/all.yaml`.

`patch-env.yaml` (dev) sets:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: internal-service
spec:
  template:
    spec:
      containers:
        - name: internal-service
          env:
            - name: PROD
              value: "false"
```

(prod patch sets `"true"`).

Apply:

```bash
kustomize build gitops/overlays/dev | kubectl apply -f -
kustomize build gitops/overlays/prod | kubectl apply -f -
```

Make does not include GitOps shortcuts (keep it simple). Use the commands above to render and apply.

## Repo layout

```
.
├── .dockerignore
├── .env.example
├── .gitignore
├── Cargo.toml
├── Dockerfile
├── kind-config.yaml
├── Makefile
├── README.md
├── src
│   └── main.rs
├── internal-service
│   ├── Chart.yaml
│   ├── values.yaml
│   ├── values-dev.yaml
│   ├── values-prod.yaml
│   └── templates
│       ├── _helpers.tpl
│       ├── deployment.yaml
│       ├── hpa.yaml
│       ├── service.yaml
│       └── NOTES.txt
└── gitops
    ├── base
    │   └── kustomization.yaml
    └── overlays
        ├── dev
        │   ├── kustomization.yaml
        │   └── patch-env.yaml
        └── prod
            ├── kustomization.yaml
            └── patch-env.yaml
```
