.DEFAULT_GOAL := help

# Minimal, developer-friendly Makefile
# Primary targets:
#   make dev  - build debug image, ensure cluster, deploy dev (PROD=false)
#   make prod - build release image, ensure cluster, deploy prod (PROD=true)
#   make stop - delete the kind cluster

# Load local overrides from .env (if present)
-include .env
export

# If using Podman as container engine, configure kind to use Podman automatically
ifeq ($(CE),podman)
export KIND_EXPERIMENTAL_PROVIDER := podman
endif

# Tools
CE ?= docker
KIND ?= kind
HELM ?= helm
KUBECTL ?= kubectl

# Extra Helm flags (e.g., -f my-values.yaml, --set, --set-json)
HELM_OPTS ?=

# Cluster config
CLUSTER ?= internal-services
KIND_CONFIG ?= kind-config.yaml

# Image config
IMAGE_HUB ?= docker.io
IMAGE_REPO ?= your-dockerhub-username/internal-service
IMAGE_TAG ?= latest
DEV_IMAGE_TAG ?= dev

# Chart + release names
CHART_DIR ?= internal-service
DEV_RELEASE ?= internal-service-dev
PROD_RELEASE ?= internal-service-prod

.PHONY: help
help: ## Show help and the three primary commands
		@echo "Usage: make [dev|prod|stop] [VAR=value]"
	@echo
	@echo "Targets:"
	@echo "  dev         - Build debug image (:$(DEV_IMAGE_TAG)), ensure cluster, deploy dev (PROD=false)"
	@echo "  prod        - Build release image (:$(IMAGE_TAG)), ensure cluster, deploy prod (PROD=true)"
	@echo "  stop        - Stop & delete the kind cluster ($(CLUSTER))"
	@echo
	@echo "Config:          Edit .env (copy from .env.example) or pass VAR=value inline"
	@echo "Common vars:     IMAGE_REPO=$(IMAGE_REPO) IMAGE_TAG=$(IMAGE_TAG) DEV_IMAGE_TAG=$(DEV_IMAGE_TAG) IMAGE_HUB=$(IMAGE_HUB)"
	@echo "Helm opts:       HELM_OPTS='-f values.yaml --set key=val --set-json …'"
	@echo "If using Podman: set CE=podman (Makefile auto-sets KIND provider to podman)"



.PHONY: dev
dev: ## Build debug image, ensure cluster, load image, scale prod down, deploy dev
	$(CE) build --build-arg PROFILE=dev --build-arg OUT_DIR=debug -t $(IMAGE_REPO):$(DEV_IMAGE_TAG) .
	$(CE) tag $(IMAGE_REPO):$(DEV_IMAGE_TAG) $(IMAGE_HUB)/$(IMAGE_REPO):$(DEV_IMAGE_TAG)
	@($(KIND) get clusters | grep -qx '$(CLUSTER)') || $(KIND) create cluster --name=$(CLUSTER) --config=$(KIND_CONFIG)
	@if [ "$(CE)" = "podman" ]; then \
	  TMP=$$(mktemp -t image.dev.XXXXXX.tar); \
	  $(CE) save -o $$TMP $(IMAGE_HUB)/$(IMAGE_REPO):$(DEV_IMAGE_TAG); \
	  $(KIND) load image-archive --name=$(CLUSTER) $$TMP; \
	  rm -f $$TMP; \
	else \
	  $(KIND) load docker-image $(IMAGE_HUB)/$(IMAGE_REPO):$(DEV_IMAGE_TAG) --name=$(CLUSTER); \
	fi
	-@$(KUBECTL) scale deploy/$(PROD_RELEASE) --replicas=0 >/dev/null 2>&1 || true
	$(HELM) upgrade --install $(DEV_RELEASE) $(CHART_DIR) \
	  --set prod=false \
	  --set image.hub=$(IMAGE_HUB) \
	  --set image.image=$(IMAGE_REPO) \
	  --set image.tag=$(DEV_IMAGE_TAG) \
	  $(HELM_OPTS)
	$(KUBECTL) rollout status deploy/$(DEV_RELEASE) --timeout=180s
	-@test -f .pf-prod.pid && kill $$(cat .pf-prod.pid) 2>/dev/null && rm -f .pf-prod.pid || true
	-@test -f .pf-dev.pid && kill $$(cat .pf-dev.pid) 2>/dev/null || true
	-@rm -f .pf-dev.pid 2>/dev/null || true
	@echo "Starting port-forward: svc/$(DEV_RELEASE) -> http://localhost:8080"
	@($(KUBECTL) port-forward svc/$(DEV_RELEASE) 8080:8080 > .pf-dev.log 2>&1 & echo $$! > .pf-dev.pid); \
	echo "pf pid: $$(cat .pf-dev.pid). Logs: .pf-dev.log"

.PHONY: prod
prod: ## Build release image, ensure cluster, load image, scale dev down, deploy prod
	$(CE) build --build-arg PROFILE=release --build-arg OUT_DIR=release -t $(IMAGE_REPO):$(IMAGE_TAG) .
	$(CE) tag $(IMAGE_REPO):$(IMAGE_TAG) $(IMAGE_HUB)/$(IMAGE_REPO):$(IMAGE_TAG)
	@($(KIND) get clusters | grep -qx '$(CLUSTER)') || $(KIND) create cluster --name=$(CLUSTER) --config=$(KIND_CONFIG)
	@if [ "$(CE)" = "podman" ]; then \
	  TMP=$$(mktemp -t image.prod.XXXXXX.tar); \
	  $(CE) save -o $$TMP $(IMAGE_HUB)/$(IMAGE_REPO):$(IMAGE_TAG); \
	  $(KIND) load image-archive --name=$(CLUSTER) $$TMP; \
	  rm -f $$TMP; \
	else \
	  $(KIND) load docker-image $(IMAGE_HUB)/$(IMAGE_REPO):$(IMAGE_TAG) --name=$(CLUSTER); \
	fi
	-@$(KUBECTL) scale deploy/$(DEV_RELEASE) --replicas=0 >/dev/null 2>&1 || true
	$(HELM) upgrade --install $(PROD_RELEASE) $(CHART_DIR) \
	  --set prod=true \
	  --set image.hub=$(IMAGE_HUB) \
	  --set image.image=$(IMAGE_REPO) \
	  --set image.tag=$(IMAGE_TAG) \
	  $(HELM_OPTS)
	$(KUBECTL) rollout status deploy/$(PROD_RELEASE) --timeout=180s
	-@test -f .pf-dev.pid && kill $$(cat .pf-dev.pid) 2>/dev/null && rm -f .pf-dev.pid || true
	-@test -f .pf-prod.pid && kill $$(cat .pf-prod.pid) 2>/dev/null || true
	-@rm -f .pf-prod.pid 2>/dev/null || true
	@echo "Starting port-forward: svc/$(PROD_RELEASE) -> http://localhost:8080"
	@($(KUBECTL) port-forward svc/$(PROD_RELEASE) 8080:8080 > .pf-prod.log 2>&1 & echo $$! > .pf-prod.pid); \
	echo "pf pid: $$(cat .pf-prod.pid). Logs: .pf-prod.log"

.PHONY: stop
stop: ## Delete the kind cluster
	-@test -f .pf-dev.pid && kill $$(cat .pf-dev.pid) 2>/dev/null || true
	-@test -f .pf-prod.pid && kill $$(cat .pf-prod.pid) 2>/dev/null || true
	-@rm -f .pf-dev.pid .pf-prod.pid .pf-dev.log .pf-prod.log 2>/dev/null || true
	$(KIND) delete cluster --name=$(CLUSTER)
