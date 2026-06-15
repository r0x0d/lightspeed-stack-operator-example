# Provider Image Selection

How `tasks/select_provider_image.yml` resolves the final container image
from provider type, GPU vendor, and optional user overrides.

## Decision tree

```mermaid
flowchart TD
    START(["select_provider_image.yml called\n_ip_type, _gpu_vendor already set"])

    START --> PTYPE{{"_ip_type?"}}

    PTYPE -->|"ramalama"| RAM_LOOKUP["Look up ramalama image\nfrom defaults.ramalama_images[_gpu_vendor]"]
    PTYPE -->|"vllm"| VLLM_LOOKUP["Look up vllm image\nfrom defaults.vllm_images[_gpu_vendor]"]

    RAM_LOOKUP --> RAM_AUTO["_provider_image_auto\n= auto-selected ramalama image"]
    VLLM_LOOKUP --> VLLM_AUTO["_provider_image_auto\n= auto-selected vllm image"]

    RAM_AUTO --> RAM_OVERRIDE{{"spec.inferenceProvider\n.ramalama.image set?"}}
    VLLM_AUTO --> VLLM_OVERRIDE{{"spec.inferenceProvider\n.vllm.image set?"}}

    RAM_OVERRIDE -->|"yes"| RAM_PIN["_provider_image\n= user-pinned image"]
    RAM_OVERRIDE -->|"no"| RAM_USE["_provider_image\n= auto-selected image"]

    VLLM_OVERRIDE -->|"yes"| VLLM_PIN["_provider_image\n= user-pinned image"]
    VLLM_OVERRIDE -->|"no"| VLLM_USE["_provider_image\n= auto-selected image"]

    RAM_PIN --> WARN_CHECK
    RAM_USE --> WARN_CHECK
    VLLM_PIN --> WARN_CHECK
    VLLM_USE --> WARN_CHECK

    WARN_CHECK{{"vllm AND\n_gpu_vendor == none?"}}
    WARN_CHECK -->|"yes"| WARN["⚠ debug warning:\nvllm without GPU is\nextremely slow"]
    WARN_CHECK -->|"no"| LOG

    WARN --> LOG["debug: log final image\nprovider / gpu_vendor / image / source"]
    LOG --> END(["_provider_image set\nreturn to main.yml"])

    style START fill:#e3f2fd,stroke:#2196F3
    style END fill:#e8f5e9,stroke:#4CAF50
    style WARN fill:#fff3e0,stroke:#FF9800
    style RAM_PIN fill:#e8f4f8,stroke:#2196F3
    style VLLM_PIN fill:#e8f4f8,stroke:#2196F3
```

## Image matrix

```mermaid
quadrantChart
    title Container image by provider × GPU vendor
    x-axis CPU-only --> GPU-accelerated
    y-axis ramalama --> vllm
    quadrant-1 vllm + GPU
    quadrant-2 vllm + CPU
    quadrant-3 ramalama + CPU
    quadrant-4 ramalama + GPU

    ramalama-cpu: [0.15, 0.2]
    ramalama-nvidia: [0.75, 0.2]
    ramalama-amd: [0.6, 0.2]
    vllm-cpu: [0.15, 0.8]
    vllm-nvidia: [0.75, 0.8]
    vllm-amd: [0.6, 0.8]
```

## Image reference table

```mermaid
graph LR
    subgraph ramalama["provider: ramalama"]
        RN["gpu: none\nquay.io/ramalama/ramalama:latest"]
        RG["gpu: nvidia\nquay.io/ramalama/ramalama-cuda:latest"]
        RA["gpu: amd\nquay.io/ramalama/ramalama-rocm:latest"]
    end

    subgraph vllm["provider: vllm"]
        VN["gpu: none\nvllm/vllm-openai:latest\n⚠ very slow"]
        VG["gpu: nvidia\nvllm/vllm-openai:latest\n(default tag = CUDA)"]
        VA["gpu: amd\nvllm/vllm-openai:latest-rocm"]
    end

    subgraph override["User image override\n(bypasses auto-selection)"]
        RO["spec.inferenceProvider\n.ramalama.image: &lt;custom&gt;"]
        VO["spec.inferenceProvider\n.vllm.image: &lt;custom&gt;"]
    end

    RO -.->|"overrides"| RN
    RO -.->|"overrides"| RG
    RO -.->|"overrides"| RA
    VO -.->|"overrides"| VN
    VO -.->|"overrides"| VG
    VO -.->|"overrides"| VA

    style RO fill:#e3f2fd,stroke:#2196F3
    style VO fill:#e3f2fd,stroke:#2196F3
    style VN fill:#fff3e0,stroke:#FF9800
```

## GPU environment variables injected per vendor

```mermaid
graph TD
    subgraph NVIDIA["_gpu_vendor: nvidia"]
        N1["CUDA_VISIBLE_DEVICES=all\n(inference + model-pull containers)"]
        N2["tolerations:\n  nvidia.com/gpu Exists NoSchedule"]
        N3["resources.limits:\n  nvidia.com/gpu: &lt;count&gt;"]
    end

    subgraph AMD["_gpu_vendor: amd"]
        A1["HIP_VISIBLE_DEVICES=all\nROCR_VISIBLE_DEVICES=all\n(vllm only)"]
        A2["tolerations:\n  amd.com/gpu Exists NoSchedule"]
        A3["resources.limits:\n  amd.com/gpu: &lt;count&gt;"]
    end

    subgraph CPU["_gpu_vendor: none"]
        C1["(no GPU env vars)"]
        C2["(no tolerations)"]
        C3["(no GPU resource limits)"]
    end
```
