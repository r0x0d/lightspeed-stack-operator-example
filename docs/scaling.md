> **EXPERIMENTAL — FOR REFERENCE AND LEARNING ONLY.** This is an example and
> experiment, not a production-ready operator. See the [README](../README.md).

# Scaling

## Overview

Every component managed by the operator — the inference backend (ramalama or vllm),
llama-stack, and lightspeed-stack — can scale independently from 1 to N replicas.

Scaling is controlled per-component via a `scaling` sub-object in the CR spec.
When `maxReplicas > minReplicas` the operator creates a `HorizontalPodAutoscaler`
(autoscaling/v2). When `maxReplicas == minReplicas` (or the `scaling` block is
omitted entirely), the HPA is deleted and the Deployment manages its own
replica count statically.

```
                    ┌──────────────────────────┐
                    │  LightspeedStack CR       │
                    │  inferenceProvider.scaling │──► HPA → inference Deployment (1…N)
                    │  llamaStack.scaling        │──► HPA → llama-stack Deployment (1…N)
                    │  lightspeedStack.scaling   │──► HPA → lightspeed-stack Deployment (1…N)
                    └──────────────────────────┘
                               │
                    All inference pods share
                    one ReadWriteMany PVC
                    (model downloaded once by Job)
```

---

## Scaling spec fields

### `spec.inferenceProvider.scaling`

| Field | Default | Description |
|---|---|---|
| `minReplicas` | `1` | Minimum inference pods. Never goes below this. |
| `maxReplicas` | `1` | Maximum inference pods. Set `> minReplicas` to enable HPA. |
| `targetCPUUtilizationPercentage` | `80` | Average CPU across all pods that triggers scale-out. |
| `targetMemoryUtilizationPercentage` | _(unset)_ | Average memory that triggers scale-out. Omit to scale on CPU only. |

### `spec.llamaStack.scaling` and `spec.lightspeedStack.scaling`

Same fields as above (`minReplicas`, `maxReplicas`, `targetCPUUtilizationPercentage`).
Memory-based scaling is not exposed for these two components — they are CPU-bound.

---

## Storage: why ReadWriteMany is required

A multi-replica Deployment requires all pods to access the same PVC simultaneously.
The default PVC access mode is `ReadWriteMany` (RWX):

```yaml
spec:
  inferenceProvider:
    storage:
      accessMode: ReadWriteMany       # default
      storageClassName: ocs-storagecluster-cephfs  # must support RWX
```

| Access mode | When to use |
|---|---|
| `ReadWriteMany` | **Recommended.** Required when `maxReplicas > 1`. All pods read the same model files concurrently. |
| `ReadWriteOnce` | Only safe when `maxReplicas == 1`. Cheaper if your cluster has no RWX StorageClass. |

### Compatible RWX StorageClasses

| Platform | StorageClass |
|---|---|
| OpenShift / ODF | `ocs-storagecluster-cephfs` |
| OpenShift / NFS | `nfs-client` |
| AWS EKS | `efs-sc` (EFS CSI driver) |
| Azure AKS | `azurefile` |
| GKE | `standard-rwx` |
| On-prem NFS | depends on NFS provisioner |

> **Important:** All inference pods mount the PVC **read-only** after the
> model-pull Job completes. The Job itself mounts it read-write to download
> the model. This prevents any replica from corrupting shared model files.

---

## The model-pull Job

With initContainers, every pod in a multi-replica Deployment would independently
try to pull the model on startup. On a cold cluster with N replicas and a 10 GB
model that means N concurrent downloads contending for the same NFS/CephFS mount.

The operator replaces initContainers with a one-shot Kubernetes **Job**:

```
reconcile starts
    │
    ├── Job name = <cr-name>-model-pull-<hash(provider:model)>
    │
    ├── Job already Completed? → skip
    │
    ├── Job not found?
    │     → Create PVC (RWX)
    │     → Create Job
    │     → Wait until Job.status.succeeded >= 1
    │           (polls every 30 s, up to 40 minutes)
    │
    └── Job done → create/update Deployment
```

**Idempotency:** The Job name includes an MD5 hash of `provider_type:model`.
If you change the model in the CR, a new Job is created for the new model;
the old Job stays in `Completed` state until its `ttlSecondsAfterFinished`
(10 minutes) expires and Kubernetes garbage-collects it.

**Failure handling:** If the Job fails 3 times (`backoffLimit: 3`), the
operator emits a clear error with the `kubectl logs` command to investigate.

---

## HPA behaviour

The HPA is created using `autoscaling/v2` with an explicit `behavior` block
designed for inference workloads:

```yaml
behavior:
  scaleUp:
    stabilizationWindowSeconds: 0      # scale out immediately on load spike
    policies:
      - type: Percent
        value: 100
        periodSeconds: 60              # double replica count every 60 s
  scaleDown:
    stabilizationWindowSeconds: 300    # wait 5 min before removing pods
    policies:
      - type: Pods
        value: 1
        periodSeconds: 60             # remove at most 1 pod per minute
```

Scale-out is aggressive (no stabilization window) because inference latency
degrades quickly under load. Scale-in is conservative (5-minute window,
1 pod/minute) to avoid oscillation under bursty traffic and to let in-flight
requests complete.

---

## topologySpreadConstraints

Both inference Deployment templates include a `topologySpreadConstraints` block
to spread pods across nodes:

```yaml
topologySpreadConstraints:
  - maxSkew: 1
    topologyKey: kubernetes.io/hostname
    whenUnsatisfiable: ScheduleAnyway
```

`ScheduleAnyway` means the scheduler tries to spread but does not block
scheduling if the cluster is too small. This is important for GPU nodes
where there may be fewer nodes than replicas. Change to `DoNotSchedule`
if strict anti-affinity is required.

---

## Scaling recommendations by use case

| Use case | inferenceProvider replicas | llamaStack replicas | lightspeedStack replicas |
|---|---|---|---|
| Development / single-node | 1 (static) | 1 (static) | 1 (static) |
| Small team production | 2–4 static | 2 static | 2 static |
| Department-scale | 2 min, 10 max, CPU 70% | 2 min, 5 max | 2 min, 10 max |
| Enterprise / 100-user peak | 5 min, 50 max, CPU 60% | 3 min, 20 max | 5 min, 100 max |

> **Note:** Inference pods are the most resource-intensive and the primary
> scaling bottleneck. lightspeed-stack is lightweight (stateless HTTP) and
> scales cheaply. llama-stack is stateful (SQLite agent/memory stores on
> emptyDir) — scaling it horizontally is safe because each replica maintains
> its own independent store; conversation continuity is maintained by the
> client passing a `conversation_id`.

---

## Switching from static to autoscaling at runtime

No downtime required. Patch the CR:

```bash
# Enable autoscaling on the inference backend
kubectl patch lss my-lightspeed --type=merge -p '{
  "spec": {
    "inferenceProvider": {
      "scaling": {
        "minReplicas": 2,
        "maxReplicas": 20,
        "targetCPUUtilizationPercentage": 70
      }
    }
  }
}'
```

On the next reconcile the operator creates the HPA. The existing Deployment
is not restarted. The HPA immediately takes over replica management.

To revert to static scaling, set `minReplicas == maxReplicas`:

```bash
kubectl patch lss my-lightspeed --type=merge -p '{
  "spec": {"inferenceProvider": {"scaling": {"minReplicas": 3, "maxReplicas": 3}}}}'
```

The operator deletes the HPA and sets `deployment.spec.replicas = 3`.
