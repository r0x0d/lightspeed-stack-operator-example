> **EXPERIMENTAL — FOR REFERENCE AND LEARNING ONLY.** This is an example and
> experiment, not a production-ready operator. See the [README](../README.md).

# Inference Provider Selection & GPU Auto-Detection

## Overview

The operator supports two local inference backends — **ramalama** and **vllm** — selectable
via `spec.inferenceProvider.type`. Both backends expose an OpenAI-compatible REST API,
so llama-stack treats them identically from a protocol perspective.

The operator also **auto-detects** available GPU hardware by querying cluster Node capacity,
and selects the appropriate container image automatically. Users can override this detection
with an explicit `spec.inferenceProvider.gpu.type` field.

---

## Choosing a provider

| | ramalama | vllm |
|---|---|---|
| **Best for** | Development, CPU workloads, easy model management | Production GPU serving, high throughput |
| **GPU required** | No (CPU is usable, slower) | Strongly recommended |
| **Model format** | `ollama://`, `huggingface://`, `oci://` | HuggingFace model ID |
| **Startup** | initContainer pre-pulls model | Downloads on first start |
| **Workload kind** | StatefulSet | Deployment |
| **Multi-replica** | No (single-pod model server) | No (single GPU PVC) |

---

## CRD fields

```yaml
spec:
  inferenceProvider:
    type: ramalama          # ramalama | vllm
    model: "ollama://granite-code:3b"
    port: 8080
    gpu:
      type: ""              # "" = auto-detect | nvidia | amd | none
      count: 1              # GPUs requested per pod
    storage:
      size: 20Gi
      storageClassName: ""  # empty = cluster default
    resources:
      requests: { cpu: "500m", memory: "2Gi" }
      limits:   { cpu: "4",    memory: "8Gi" }
    ramalama:
      image: ""             # optional image pin (ramalama only)
    vllm:
      image: ""             # optional image pin (vllm only)
      extraArgs: []         # extra CLI args to vllm serve
```

### `gpu.type` values

| Value | Meaning |
|---|---|
| `""` (empty) | Auto-detect — operator queries Node GPU capacity at reconcile time |
| `nvidia` | Force CUDA image + `nvidia.com/gpu` resource limit |
| `amd` | Force ROCm image + `amd.com/gpu` resource limit |
| `none` | CPU-only — no GPU resource requested |

---

## GPU auto-detection

### How it works

The operator queries all `Node` objects in the cluster and sums their
`status.capacity` for `nvidia.com/gpu` and `amd.com/gpu`:

```
tasks/detect_gpu.yml
  └── kubernetes.core.k8s_info (kind: Node)
        └── sum status.capacity["nvidia.com/gpu"]  → _nvidia_total
        └── sum status.capacity["amd.com/gpu"]     → _amd_total
  └── derive _gpu_vendor:
        nvidia_total > 0 → "nvidia"
        amd_total > 0    → "amd"   (only if no nvidia)
        otherwise        → "none"
```

NVIDIA takes precedence over AMD in heterogeneous clusters because
CUDA images are more broadly tested.

### Result written to `.status`

```yaml
status:
  inferenceProvider:
    gpuVendor: nvidia          # detected or overridden vendor
    gpuSource: auto-detected   # "auto-detected" | "user-override"
    image: quay.io/ramalama/ramalama-cuda:latest
```

This lets users see exactly which image was chosen and why:

```bash
kubectl get lss my-lightspeed -o jsonpath='{.status.inferenceProvider}'
```

### Override auto-detection

When the cluster has GPUs but you want to run CPU-only (e.g. for a test
namespace that should not consume GPU quota):

```yaml
spec:
  inferenceProvider:
    gpu:
      type: none
```

When the operator detects the wrong vendor (e.g. a heterogeneous cluster
where your workload node has AMD GPUs):

```yaml
spec:
  inferenceProvider:
    gpu:
      type: amd
```

---

## Image selection matrix

`tasks/select_provider_image.yml` implements the following lookup:

### ramalama

| GPU vendor | Image |
|---|---|
| `none` | `quay.io/ramalama/ramalama:latest` |
| `nvidia` | `quay.io/ramalama/ramalama-cuda:latest` |
| `amd` | `quay.io/ramalama/ramalama-rocm:latest` |

### vllm

| GPU vendor | Image |
|---|---|
| `none` | `vllm/vllm-openai:latest` (CPU, very slow) |
| `nvidia` | `vllm/vllm-openai:latest` (default tag includes CUDA) |
| `amd` | `vllm/vllm-openai:latest-rocm` |

> **Warning:** Running vllm on CPU is supported by the operator but
> strongly discouraged. The operator emits a warning log when
> `type: vllm` and `gpu_vendor: none` are combined.

### Pinning a specific image

Override the auto-selected image without changing GPU resource behaviour:

```yaml
spec:
  inferenceProvider:
    type: ramalama
    gpu:
      type: nvidia     # still requests nvidia.com/gpu limit
    ramalama:
      image: quay.io/ramalama/ramalama-cuda:v0.9.1   # pinned version
```

---

## Provider reconciliation flow

```
tasks/main.yml
  │
  ├── detect_gpu.yml
  │     ├── (if gpu.type != "") → _gpu_vendor = spec value
  │     └── (if gpu.type == "") → query Nodes → _gpu_vendor = auto
  │
  ├── select_provider_image.yml
  │     ├── look up _provider_image from image matrix
  │     ├── apply user override (ramalama.image / vllm.image) if set
  │     └── warn if vllm + no GPU
  │
  ├── ramalama.yml  (when type == ramalama)
  │     ├── PVC  → <name>-inference-models
  │     ├── StatefulSet → <name>-inference  (uses ramalama_statefulset.yaml.j2)
  │     └── Service → <name>-inference
  │
  ├── vllm.yml  (when type == vllm)
  │     ├── PVC  → <name>-inference-models
  │     ├── Deployment → <name>-inference  (uses vllm_deployment.yaml.j2)
  │     └── Service → <name>-inference
  │
  ├── llama_stack.yml  (always)
  │     ├── ConfigMap → run.yaml pointing at <name>-inference:<port>/v1
  │     ├── Deployment → <name>-llama-stack
  │     └── Service → <name>-llama-stack
  │
  └── lightspeed_stack.yml  (always)
        ├── ConfigMap → lightspeed-stack.yaml pointing at <name>-llama-stack
        ├── Deployment → <name>-lightspeed-stack
        ├── Service → <name>-lightspeed-stack
        └── Route → <name>-lightspeed-stack  (when ingress.enabled)
```

Notice that both `ramalama.yml` and `vllm.yml` create a Service named
`<name>-inference`. This is intentional — the llama-stack ConfigMap always
points at `<name>-inference` regardless of which backend is active, so
switching providers only requires changing `spec.inferenceProvider.type`
and re-applying the CR.

---

## Switching providers at runtime

Because the inference Service name is stable (`<name>-inference`), you can
switch from ramalama to vllm (or vice versa) by patching the CR:

```bash
kubectl patch lss my-lightspeed --type=merge -p '
  {"spec": {"inferenceProvider": {"type": "vllm", "model": "meta-llama/Llama-3.2-1B-Instruct"}}}'
```

The operator will:
1. Delete the old provider's StatefulSet/Deployment (via `state: absent`)
2. Create the new provider's workload
3. Leave the `<name>-inference` Service in place (no llama-stack restart needed)

> **Note:** The PVC (`<name>-inference-models`) is **not** deleted on
> provider switch to avoid losing cached model data. If you switch from
> ramalama to vllm and back, the old model files remain on the PVC. If
> you need to reclaim space, delete the PVC manually.

---

## RBAC additions

GPU detection requires the operator to read `Node` objects.
The following rule is included in `config/rbac/role.yaml`:

```yaml
- apiGroups: [""]
  resources: ["nodes"]
  verbs: ["get", "list"]
```
