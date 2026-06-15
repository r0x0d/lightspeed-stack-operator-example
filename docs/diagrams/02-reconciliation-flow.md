# Reconciliation Flow

How the Ansible role executes every time a `LightspeedStack` CR is created,
updated, or when `reconcilePeriod: 60s` fires.

```mermaid
flowchart TD
    START(["CR event\n(create / update / 60s tick)"])

    START --> LABELS["1. Set _common_labels\napp.k8s.io/name, managed-by, part-of"]

    LABELS --> MERGE_IP["2a. Merge inferenceProvider spec\n_ip_type, _ip_model, _ip_port\n_ip_gpu_*, _ip_storage_*, _ip_scaling_*"]
    MERGE_IP --> MERGE_LL["2b. Merge llamaStack spec\n_llama_stack_port, _llama_stack_scaling_*"]
    MERGE_LL --> MERGE_LS["2c. Merge lightspeedStack spec\n_ls_port, _ls_scaling_*, _ls_ingress_*"]

    MERGE_LS --> GPU["3. detect_gpu.yml\n(see GPU detection diagram)"]
    GPU --> IMAGE["4. select_provider_image.yml\n(see Provider Image diagram)"]

    IMAGE --> PTYPE{{"spec.inferenceProvider.type?"}}

    PTYPE -->|"ramalama"| RAM["5a. ramalama.yml"]
    PTYPE -->|"vllm"| VLLM["5b. vllm.yml"]
    PTYPE -->|"other"| FAIL(["❌ fail task\nUnsupported provider"])

    subgraph RAM_TASKS["ramalama.yml"]
        RAM --> R1["model_pull_job.yml\n(PVC + Job + wait)"]
        R1 --> R2["Ensure Deployment\n(ramalama_deployment.yaml.j2)"]
        R2 --> R3["Ensure Service\nname-inference:8080"]
        R3 --> R4["hpa.yml\nfor inference"]
    end

    subgraph VLLM_TASKS["vllm.yml"]
        VLLM --> V1["model_pull_job.yml\n(PVC + Job + wait)"]
        V1 --> V2["Ensure Deployment\n(vllm_deployment.yaml.j2)"]
        V2 --> V3["Ensure Service\nname-inference:8080"]
        V3 --> V4["hpa.yml\nfor inference"]
    end

    R4 --> LLAMA["6. llama_stack.yml"]
    V4 --> LLAMA

    subgraph LLAMA_TASKS["llama_stack.yml"]
        LLAMA --> L1["Ensure ConfigMap\n(run.yaml → points at name-inference)"]
        L1 --> L2["Ensure Deployment\n(llama_stack_deployment.yaml.j2)"]
        L2 --> L3["Ensure Service\nname-llama-stack:8321"]
        L3 --> L4["hpa.yml\nfor llama-stack"]
    end

    L4 --> LSS["7. lightspeed_stack.yml"]

    subgraph LSS_TASKS["lightspeed_stack.yml"]
        LSS --> S1["Ensure ConfigMap\n(lightspeed-stack.yaml → points at name-llama-stack)"]
        S1 --> S2["Ensure Deployment\n(lightspeed_stack_deployment.yaml.j2)"]
        S2 --> S3["Ensure Service\nname-lightspeed-stack:8080"]
        S3 --> S4["hpa.yml\nfor lightspeed-stack"]
        S4 --> S5{{"ingress.enabled?"}}
        S5 -->|"true"| S6["Ensure Route\nstate: present"]
        S5 -->|"false"| S7["Delete Route\nstate: absent"]
    end

    S6 --> STATUS["8. k8s_status\nPatch CR .status\n(provider, gpuVendor, urls, scaling)"]
    S7 --> STATUS

    STATUS --> END(["✅ Reconcile complete"])

    style FAIL fill:#ffebee,stroke:#f44336
    style END fill:#e8f5e9,stroke:#4CAF50
    style START fill:#e3f2fd,stroke:#2196F3
```
