# GPU Detection Flow

How `tasks/detect_gpu.yml` determines the GPU vendor and selects the
correct container image. Runs on every reconcile.

```mermaid
flowchart TD
    START(["detect_gpu.yml called"])

    START --> CHECK_OVERRIDE{{"spec.inferenceProvider\n.gpu.type != empty?"}}

    CHECK_OVERRIDE -->|"yes (nvidia / amd / none)"| MANUAL["Use user-supplied value\n_gpu_vendor = spec value\ngpuSource = 'user-override'"]

    CHECK_OVERRIDE -->|"no (auto-detect)"| QUERY["kubernetes.core.k8s_info\nkind: Node\nfetch ALL cluster nodes"]

    QUERY --> SUM["Sum GPU capacity\nacross all nodes"]

    SUM --> NVIDIA_SUM["_nvidia_total =\nΣ status.capacity\n  ['nvidia.com/gpu']"]
    SUM --> AMD_SUM["_amd_total =\nΣ status.capacity\n  ['amd.com/gpu']"]

    NVIDIA_SUM --> VENDOR{{"nvidia_total > 0?"}}
    AMD_SUM --> VENDOR

    VENDOR -->|"yes"| SET_NVIDIA["_gpu_vendor = 'nvidia'\ngpuSource = 'auto-detected'"]
    VENDOR -->|"no → amd_total > 0?"| AMD_CHECK{{"amd_total > 0?"}}
    AMD_CHECK -->|"yes"| SET_AMD["_gpu_vendor = 'amd'\ngpuSource = 'auto-detected'"]
    AMD_CHECK -->|"no"| SET_NONE["_gpu_vendor = 'none'\ngpuSource = 'auto-detected'"]

    MANUAL --> DERIVE
    SET_NVIDIA --> DERIVE
    SET_AMD --> DERIVE
    SET_NONE --> DERIVE

    DERIVE["Derive resource key & count\n_gpu_resource_key:\n  nvidia → 'nvidia.com/gpu'\n  amd    → 'amd.com/gpu'\n  none   → ''\n_gpu_count = spec.gpu.count (default 1)"]

    DERIVE --> LOG["debug: log vendor / source / count"]
    LOG --> END(["Return to\nselect_provider_image.yml"])

    style START fill:#e3f2fd,stroke:#2196F3
    style END fill:#e8f5e9,stroke:#4CAF50
    style MANUAL fill:#fff3e0,stroke:#FF9800
    style SET_NVIDIA fill:#e8f5e9,stroke:#4CAF50
    style SET_AMD fill:#fce4ec,stroke:#E91E63
    style SET_NONE fill:#f5f5f5,stroke:#9E9E9E
```

## GPU vendor → Kubernetes resource key

```mermaid
graph LR
    subgraph Detection["GPU vendor detection"]
        N["nvidia.com/gpu\nin Node capacity"]
        A["amd.com/gpu\nin Node capacity"]
        NO["neither found"]
    end

    subgraph Result["_gpu_vendor"]
        RN["nvidia"]
        RA["amd"]
        RX["none"]
    end

    subgraph ResourceKey["_gpu_resource_key\n(injected into pod spec)"]
        KN["nvidia.com/gpu: N"]
        KA["amd.com/gpu: N"]
        KX["(no GPU limit)"]
    end

    subgraph EnvVar["GPU env var\n(injected into containers)"]
        EN["CUDA_VISIBLE_DEVICES: all"]
        EA["HIP_VISIBLE_DEVICES: all\nROCR_VISIBLE_DEVICES: all"]
        EX["(none)"]
    end

    N --> RN --> KN --> EN
    A --> RA --> KA --> EA
    NO --> RX --> KX --> EX
```

## Precedence rule for heterogeneous clusters

When a cluster has both NVIDIA and AMD GPU nodes, NVIDIA takes precedence.
This avoids non-determinism and matches the more common testing baseline.
Override explicitly with `spec.inferenceProvider.gpu.type: amd` if needed.
