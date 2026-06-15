# Operator metadata
OPERATOR_NAME     ?= lightspeed-stack-operator
OPERATOR_VERSION  ?= 0.1.0
IMG               ?= quay.io/rh-lightspeed/$(OPERATOR_NAME):v$(OPERATOR_VERSION)
BUNDLE_IMG        ?= quay.io/rh-lightspeed/$(OPERATOR_NAME)-bundle:v$(OPERATOR_VERSION)

# Tools
OPERATOR_SDK      ?= operator-sdk
KUSTOMIZE         ?= kustomize
OC                ?= oc
KUBECTL           ?= kubectl

# Namespace to deploy into (override with NAMESPACE=my-ns)
NAMESPACE         ?= lightspeed-stack

.PHONY: help
help: ## Print this help
	@awk 'BEGIN{FS=":.*##"} /^[a-zA-Z_-]+:.*?##/ {printf "  %-28s %s\n",$$1,$$2}' $(MAKEFILE_LIST)

##@ Build

.PHONY: build
build: ## Build the operator container image
	podman build -t $(IMG) -f Dockerfile .

.PHONY: push
push: ## Push the operator container image
	podman push $(IMG)

##@ Deploy

.PHONY: install
install: ## Install CRDs into the cluster
	$(KUSTOMIZE) build config/crd | $(KUBECTL) apply -f -

.PHONY: uninstall
uninstall: ## Remove CRDs from the cluster
	$(KUSTOMIZE) build config/crd | $(KUBECTL) delete --ignore-not-found=true -f -

.PHONY: deploy
deploy: install ## Deploy operator to the cluster
	$(KUBECTL) create namespace $(NAMESPACE) --dry-run=client -o yaml | $(KUBECTL) apply -f -
	cd config/manager && $(KUSTOMIZE) edit set image controller=$(IMG)
	$(KUSTOMIZE) build config/default | $(KUBECTL) apply -f -

.PHONY: undeploy
undeploy: ## Remove operator from the cluster
	$(KUSTOMIZE) build config/default | $(KUBECTL) delete --ignore-not-found=true -f -

##@ OLM / Bundle

.PHONY: bundle
bundle: ## Generate operator bundle
	$(OPERATOR_SDK) generate bundle \
		--overwrite \
		--version $(OPERATOR_VERSION) \
		--package $(OPERATOR_NAME) \
		--output-dir bundle \
		--channels alpha \
		--default-channel alpha

.PHONY: bundle-build
bundle-build: ## Build bundle image
	podman build -f bundle.Dockerfile -t $(BUNDLE_IMG) .

.PHONY: bundle-push
bundle-push: ## Push bundle image
	podman push $(BUNDLE_IMG)

##@ Run (local, requires kubeconfig)

.PHONY: run
run: install ## Run operator locally against active cluster
	$(OPERATOR_SDK) run --watches-file=watches.yaml \
		--ansible-verbosity=2

##@ Sample

.PHONY: sample-apply
sample-apply: ## Apply the sample LightspeedStack CR
	$(KUBECTL) apply -n $(NAMESPACE) -f config/samples/lightspeed_v1alpha1_lightspeedstack.yaml

.PHONY: sample-delete
sample-delete: ## Delete the sample LightspeedStack CR
	$(KUBECTL) delete -n $(NAMESPACE) -f config/samples/lightspeed_v1alpha1_lightspeedstack.yaml --ignore-not-found=true
