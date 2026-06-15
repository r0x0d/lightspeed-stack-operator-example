> **EXPERIMENTAL — FOR REFERENCE AND LEARNING ONLY.** This is an example and
> experiment, not a production-ready operator. See the [README](../README.md).

# lightspeed-stack-operator — File Reference

## Architecture overview

```
kubectl apply LightspeedStack CR
        │
  watches.yaml fires
        │
  tasks/main.yml — reads spec, computes vars
        │
        ├── tasks/ramalama.yml
        │       PVC + StatefulSet + Service
        │
        ├── tasks/llama_stack.yml
        │       ConfigMap (run.yaml) + Deployment + Service
        │
        └── tasks/lightspeed_stack.yml
                ConfigMap (lightspeed-stack.yaml) + Deployment + Service + Route (optional)
        │
  k8s_status — writes .status back to CR
```

At runtime the three components form a chain:

```
User → lightspeed-stack (REST API)
           → llama-stack (middleware / agentic layer)
               → ramalama (OpenAI-compat inference, local model on PVC)
```

---

## Top-level files

### `PROJECT`

Machine-readable metadata consumed by `operator-sdk` tooling (e.g. `operator-sdk generate bundle`).

| Field | Value | Purpose |
|---|---|---|
| `domain` | `lightspeed.ai` | API group suffix — full group becomes `lightspeed.lightspeed.ai` |
| `layout` | `ansible.sdk.operatorframework.io/v1` | Declares this as an Ansible operator (not Go, not Helm) |
| `resources[0].kind` | `LightspeedStack` | The one CRD this operator owns |

---

### `watches.yaml`

The **heart of the Ansible operator event loop**. The `ansible-operator` binary reads this at startup.

```yaml
- version: v1alpha1
  group: lightspeed.lightspeed.ai
  kind: LightspeedStack
  role: lightspeedstack
  reconcilePeriod: 60s
  manageStatus: true
  watchDependentResources: true
```

| Field | Purpose |
|---|---|
| `role` | Which Ansible role to run on every reconcile event |
| `reconcilePeriod` | Re-reconcile every 60 s even without a change (drift detection) |
| `manageStatus` | Allows the operator to write `.status` on the CR |
| `watchDependentResources` | If a child resource (Deployment, Service, …) is modified or deleted, trigger a reconcile automatically |

---

### `requirements.yml`

Declares Ansible Galaxy collections installed during `docker build`.

| Collection | Used for |
|---|---|
| `operator_sdk.util` | `k8s_status` module — writes `.status` back to the CR |
| `kubernetes.core` | `kubernetes.core.k8s` — applies/deletes every Kubernetes resource |
| `community.general` | General utilities (string filters, etc.) |

---

### `Dockerfile`

Builds the operator container image from the official `ansible-operator` base image.

```
FROM quay.io/operator-framework/ansible-operator:v1.38.0
  → ansible-galaxy collection install -r requirements.yml
  → COPY watches.yaml
  → COPY roles/
  → USER 1001   # non-root, required by OpenShift restricted SCC
```

---

### `Makefile`

Developer workflow entrypoint. All variable defaults can be overridden on the command line.

| Target | What it does |
|---|---|
| `make build` | Build operator image with podman |
| `make push` | Push image to registry |
| `make install` | Apply CRDs only (no operator pod) |
| `make deploy` | Full deploy: namespace + CRDs + RBAC + operator Deployment |
| `make undeploy` | Remove all operator resources from cluster |
| `make run` | Run operator locally against active kubeconfig cluster (dev mode) |
| `make bundle` | Generate OLM bundle metadata for OperatorHub distribution |
| `make sample-apply` | Apply the example `LightspeedStack` CR |
| `make sample-delete` | Delete the example CR |

---

## `config/` — Kubernetes manifests

### `config/crd/bases/lightspeed.lightspeed.ai_lightspeedstacks.yaml`

The **Custom Resource Definition** — teaches Kubernetes about the new `LightspeedStack` resource type.

Key features:

- **Short name `lss`** — enables `kubectl get lss`
- **`status` subresource** — separates `.status` writes (operator) from `.spec` writes (user)
- **`additionalPrinterColumns`** — adds `MODEL` and `READY` columns to `kubectl get lss` output
- **OpenAPI v3 schema** — Kubernetes validates every CR against this before accepting it

The spec is divided into three sections:

#### `spec.ramalama`

| Field | Default | Description |
|---|---|---|
| `image` | `quay.io/ramalama/ramalama:latest` | Container image |
| `model` | `ollama://granite-code:3b` | Model reference (`ollama://`, `huggingface://`, `oci://`) |
| `port` | `8080` | Port for the OpenAI-compatible API |
| `gpu` | `false` | When `true`, requests `nvidia.com/gpu: 1` and adds GPU toleration |
| `storage.size` | `20Gi` | PVC size for downloaded model weights |
| `storage.storageClassName` | _(cluster default)_ | StorageClass for the PVC |
| `resources` | see defaults | Pod resource requests/limits |

#### `spec.llamaStack`

| Field | Default | Description |
|---|---|---|
| `image` | `docker.io/llamastack/distribution-remote-vllm:latest` | Container image |
| `port` | `8321` | llama-stack server port |
| `replicas` | `1` | Deployment replica count |
| `resources` | see defaults | Pod resource requests/limits |

#### `spec.lightspeedStack`

| Field | Default | Description |
|---|---|---|
| `image` | `quay.io/redhat-lightspeed/lightspeed-stack:latest` | Container image |
| `port` | `8080` | Service port |
| `replicas` | `1` | Deployment replica count |
| `authEnabled` | `false` | Enables Kubernetes token auth (`k8s` module vs `noop`) |
| `resources` | see defaults | Pod resource requests/limits |
| `ingress.enabled` | `false` | Create an OpenShift Route |
| `ingress.host` | _(auto)_ | Route hostname; auto-generated by OpenShift when empty |
| `ingress.tls` | `true` | Edge TLS termination on the Route |

---

### `config/rbac/role.yaml`

**ClusterRole** listing exactly what the operator pod is permitted to do — least-privilege.

| API group | Resources | Reason |
|---|---|---|
| `lightspeed.lightspeed.ai` | `lightspeedstacks`, `/status`, `/finalizers` | Read/write the CRD itself |
| `""` (core) | `configmaps`, `services`, `pvcs`, `serviceaccounts` | Resources the role creates |
| `apps` | `deployments`, `statefulsets` | Workload management |
| `route.openshift.io` | `routes`, `routes/custom-host` | Optional OpenShift Route |
| `""` (core) | `events` | Emit Kubernetes events for debugging |
| `coordination.k8s.io` | `leases` | Leader election (single active reconciler) |

### `config/rbac/service_account.yaml`

The `ServiceAccount` the operator pod runs under.

### `config/rbac/role_binding.yaml`

Binds the `ClusterRole` to the `ServiceAccount`.

---

### `config/manager/manager.yaml`

The **operator pod's own Deployment**. Notable settings:

| Setting | Value | Purpose |
|---|---|---|
| `ANSIBLE_GATHERING` | `explicit` | Disables Ansible fact gathering — speeds up every reconcile |
| `runner` emptyDir | `/tmp/ansible-operator/runner` | ansible-runner working state |
| Health probes | port `6789` | Built-in health server exposed by `ansible-operator` |
| Security context | `runAsNonRoot`, `allowPrivilegeEscalation: false`, all caps dropped | OpenShift `restricted` SCC compatible |

---

### `config/default/kustomization.yaml`

Top-level Kustomize overlay that composes CRD + RBAC + Manager manifests and sets the operator image. Used by `make deploy`.

---

### `config/samples/lightspeed_v1alpha1_lightspeedstack.yaml`

The **user-facing API** — the YAML an end user writes and applies to the cluster. When applied, the operator wakes up and makes it real. All fields map 1:1 to the CRD schema.

Example:

```yaml
apiVersion: lightspeed.lightspeed.ai/v1alpha1
kind: LightspeedStack
metadata:
  name: my-lightspeed
spec:
  ramalama:
    model: "ollama://granite-code:3b"
    gpu: false
    storage:
      size: 20Gi
  llamaStack:
    replicas: 1
  lightspeedStack:
    authEnabled: false
    ingress:
      enabled: true
      tls: true
```

---

## `roles/lightspeedstack/` — The Ansible role

### `defaults/main.yml`

Lowest-priority variable layer — **fallback values** used when a field is omitted from the CR spec.

These mirror the CRD defaults and should be kept in sync with them. The `tasks/main.yml` always prefers `spec.*` over these via the `| default(...)` Jinja2 filter.

---

### `tasks/main.yml`

**Reconciliation entry point** — run on every `LightspeedStack` event. Four sequential steps:

1. Compute `_common_labels` (shared across all child resources)
2. Merge CR `spec.*` fields with role defaults into prefixed facts (`_ramalama_*`, `_llama_stack_*`, `_ls_*`)
3. Delegate to the three sub-task files **in dependency order**:
   - ramalama → llama-stack (needs ramalama Service URL) → lightspeed-stack (needs llama-stack Service URL)
4. Write `.status` back to the CR using `operator_sdk.util.k8s_status`

---

### `tasks/ramalama.yml`

Creates the three Kubernetes objects for ramalama:

| Resource | Name pattern | Purpose |
|---|---|---|
| `PersistentVolumeClaim` | `<cr-name>-ramalama-models` | Stores pulled model weights across pod restarts |
| `StatefulSet` | `<cr-name>-ramalama` | Runs `ramalama serve`; uses a template for GPU conditionals |
| `Service` (ClusterIP) | `<cr-name>-ramalama` | DNS name llama-stack uses to reach ramalama |

All resources use `state: present` — `kubernetes.core.k8s` creates or updates idempotently.

---

### `tasks/llama_stack.yml`

Creates three resources for llama-stack:

| Resource | Name pattern | Purpose |
|---|---|---|
| `ConfigMap` | `<cr-name>-llama-stack-config` | Contains the generated `run.yaml` (see template) |
| `Deployment` | `<cr-name>-llama-stack` | Runs the llama-stack server |
| `Service` (ClusterIP) | `<cr-name>-llama-stack` | DNS name lightspeed-stack uses to reach llama-stack |

---

### `tasks/lightspeed_stack.yml`

Creates up to four resources for lightspeed-stack:

| Resource | Name pattern | Condition |
|---|---|---|
| `ConfigMap` | `<cr-name>-lightspeed-stack-config` | Always |
| `Deployment` | `<cr-name>-lightspeed-stack` | Always |
| `Service` (ClusterIP) | `<cr-name>-lightspeed-stack` | Always |
| `Route` | `<cr-name>-lightspeed-stack` | `spec.lightspeedStack.ingress.enabled: true` |

The Route uses `state: "{{ 'present' if _ls_ingress_enabled else 'absent' }}"` — if you later disable ingress in the CR, the Route is deleted on the next reconcile.

---

## `roles/lightspeedstack/templates/`

Templates are Jinja2 files rendered at reconcile time by `lookup('template', '...') | from_yaml`. They have access to all role vars.

### `ramalama_statefulset.yaml.j2`

The most complex template. Key design decisions:

**StatefulSet (not Deployment)**
ramalama uses a PVC for model storage. A StatefulSet prevents two pods from racing to write the same model directory.

**initContainer `model-pull`**
Calls `ramalama pull <model>` before the main container starts. Without this, the readiness probe would fail for however long it takes to download a multi-GB model.

**GPU conditional blocks**
```jinja
{% if _ramalama_gpu %}
tolerations:
  - key: nvidia.com/gpu ...
{% endif %}
```
When `spec.ramalama.gpu: true`, the template adds:
- Node toleration for `nvidia.com/gpu`
- `CUDA_VISIBLE_DEVICES: "0"` env var
- `nvidia.com/gpu: "1"` resource limit

**Health probes**
Both liveness and readiness probes hit `GET /v1/models` — ramalama's OpenAI-compatible endpoint — confirming the model is loaded and serving.

---

### `llama_stack_configmap.yaml.j2`

Generates a complete llama-stack `run.yaml` inside a ConfigMap.

The inference provider URL is wired automatically from the CR name:

```yaml
url: http://{{ ansible_operator_meta.name }}-ramalama:{{ _ramalama_port }}/v1
```

The model ID strips the scheme prefix (`ollama://`, `huggingface://`) to produce the bare name expected by vllm:

```jinja
provider_model_id: {{ _ramalama_model | regex_replace('^[^/]+//', '') }}
```

---

### `llama_stack_deployment.yaml.j2`

Deployment for the llama-stack server. Mounts the ConfigMap at `/etc/llama-stack/run.yaml` and provides an `emptyDir` at `/tmp` for SQLite stores (agents, FAISS, conversation cache).

---

### `lightspeed_stack_configmap.yaml.j2`

Generates the `lightspeed-stack.yaml` config from the upstream project format. The llama-stack URL is wired from the CR name:

```yaml
url: http://{{ ansible_operator_meta.name }}-llama-stack:{{ _llama_stack_port }}
```

Authentication module switches based on `authEnabled`:

```jinja
module: "{{ 'k8s' if _ls_auth_enabled else 'noop' }}"
```

---

### `lightspeed_stack_deployment.yaml.j2`

Deployment for the lightspeed-stack server. Mounts the ConfigMap at `/etc/lightspeed-stack/` and an `emptyDir` at `/tmp/data` for the SQLite conversation cache.

---

## Naming conventions

All child resources are named `<cr-name>-<component>` so multiple `LightspeedStack` instances can coexist in the same namespace without collision.

| CR name | ramalama Service | llama-stack Service | lightspeed-stack Service |
|---|---|---|---|
| `my-lightspeed` | `my-lightspeed-ramalama:8080` | `my-lightspeed-llama-stack:8321` | `my-lightspeed-lightspeed-stack:8080` |
| `dev` | `dev-ramalama:8080` | `dev-llama-stack:8321` | `dev-lightspeed-stack:8080` |
