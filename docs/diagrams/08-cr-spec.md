# CR Spec Structure

Complete field map of the `LightspeedStack` Custom Resource.

## Full spec tree

```mermaid
graph LR
    CR["LightspeedStack CR"]

    CR --> IP["spec.inferenceProvider"]
    CR --> LL["spec.llamaStack"]
    CR --> LS["spec.lightspeedStack"]

    IP --> IP_TYPE["type\nramalama | vllm\ndefault: ramalama"]
    IP --> IP_MODEL["model\ndefault: ollama://granite-code:3b"]
    IP --> IP_PORT["port\ndefault: 8080"]
    IP --> IP_GPU["gpu"]
    IP --> IP_SCALING["scaling"]
    IP --> IP_STORAGE["storage"]
    IP --> IP_RES["resources"]
    IP --> IP_RAM["ramalama"]
    IP --> IP_VLLM["vllm"]

    IP_GPU --> GPU_TYPE["type\n'' | nvidia | amd | none\ndefault: '' (auto-detect)"]
    IP_GPU --> GPU_COUNT["count\ndefault: 1"]

    IP_SCALING --> SC_MIN["minReplicas\ndefault: 1"]
    IP_SCALING --> SC_MAX["maxReplicas\ndefault: 1"]
    IP_SCALING --> SC_CPU["targetCPUUtilizationPercentage\ndefault: 80"]
    IP_SCALING --> SC_MEM["targetMemoryUtilizationPercentage\n(optional)"]

    IP_STORAGE --> ST_SIZE["size\ndefault: 20Gi"]
    IP_STORAGE --> ST_CLASS["storageClassName\n(optional)"]
    IP_STORAGE --> ST_MODE["accessMode\nReadWriteMany | ReadWriteOnce\ndefault: ReadWriteMany"]

    IP_RES --> RES_REQ["requests\ncpu / memory"]
    IP_RES --> RES_LIM["limits\ncpu / memory"]

    IP_RAM --> RAM_IMG["image\n(optional override)"]
    IP_VLLM --> VLLM_IMG["image\n(optional override)"]
    IP_VLLM --> VLLM_ARGS["extraArgs\n[]string"]

    LL --> LL_IMG["image"]
    LL --> LL_PORT["port\ndefault: 8321"]
    LL --> LL_SCALING["scaling\nminReplicas / maxReplicas\ntargetCPUUtilizationPercentage"]
    LL --> LL_RES["resources"]

    LS --> LS_IMG["image"]
    LS --> LS_PORT["port\ndefault: 8080"]
    LS --> LS_SCALING["scaling\nminReplicas / maxReplicas\ntargetCPUUtilizationPercentage"]
    LS --> LS_AUTH["authEnabled\ndefault: false"]
    LS --> LS_RES["resources"]
    LS --> LS_ING["ingress"]

    LS_ING --> ING_EN["enabled\ndefault: false"]
    LS_ING --> ING_HOST["host\n(optional, auto-gen if empty)"]
    LS_ING --> ING_TLS["tls\ndefault: true"]

    style IP fill:#fff3e0,stroke:#FF9800
    style LL fill:#f3e5f5,stroke:#9C27B0
    style LS fill:#e8f5e9,stroke:#4CAF50
    style IP_GPU fill:#e3f2fd,stroke:#2196F3
    style IP_SCALING fill:#fce4ec,stroke:#E91E63
    style IP_STORAGE fill:#e0f2f1,stroke:#009688
```

## Status fields written by the operator

```mermaid
graph LR
    STATUS["LightspeedStack\n.status"]

    STATUS --> S_IP["inferenceProvider"]
    STATUS --> S_LL["llamaStack"]
    STATUS --> S_LS["lightspeedStack"]
    STATUS --> S_COND["conditions"]

    S_IP --> SIP_TYPE["type"]
    S_IP --> SIP_MODEL["model"]
    S_IP --> SIP_IMG["image\n(resolved container image)"]
    S_IP --> SIP_GPU["gpuVendor\nnvidia | amd | none"]
    S_IP --> SIP_SRC["gpuSource\nauto-detected | user-override"]
    S_IP --> SIP_PORT["port"]
    S_IP --> SIP_SCALE["scaling\nmin / max / hpaEnabled"]

    S_LL --> SLL_URL["url\nhttp://name-llama-stack:8321"]
    S_LL --> SLL_SCALE["scaling\nmin / max"]

    S_LS --> SLS_URL["url\nhttp://name-lightspeed-stack:8080"]
    S_LS --> SLS_SCALE["scaling\nmin / max"]

    S_COND --> COND["type: Ready\nstatus: True | False\nreason: ReconcileComplete\nmessage: summary"]

    style STATUS fill:#e3f2fd,stroke:#2196F3
```

## Minimal vs maximal CR example

```mermaid
graph TD
    subgraph MINIMAL["Minimal CR (all defaults)"]
        M["apiVersion: lightspeed.lightspeed.ai/v1alpha1\nkind: LightspeedStack\nmetadata:\n  name: my-stack\nspec: {}"]
    end

    subgraph RESULT_MIN["Resulting configuration"]
        RM1["provider: ramalama"]
        RM2["model: ollama://granite-code:3b"]
        RM3["gpu: auto-detected"]
        RM4["replicas: 1 (all components)"]
        RM5["storage: 20Gi RWX"]
        RM6["no Route, no HPA, no auth"]
    end

    subgraph MAXIMAL["Full CR (all fields set)"]
        X["spec:\n  inferenceProvider:\n    type: vllm\n    model: meta-llama/...\n    gpu: {type: nvidia, count: 2}\n    scaling: {min: 5, max: 100, cpu: 60, mem: 75}\n    storage: {size: 100Gi, accessMode: RWM}\n    vllm: {extraArgs: [...]}\n  llamaStack:\n    scaling: {min: 3, max: 20}\n  lightspeedStack:\n    authEnabled: true\n    scaling: {min: 5, max: 100}\n    ingress: {enabled: true, tls: true}"]
    end

    subgraph RESULT_MAX["Resulting configuration"]
        RX1["provider: vllm + CUDA image"]
        RX2["3 HPAs (inference/llama/ls)"]
        RX3["100Gi RWX PVC"]
        RX4["OpenShift Route (TLS)"]
        RX5["k8s auth module"]
    end

    MINIMAL --> RESULT_MIN
    MAXIMAL --> RESULT_MAX
```
