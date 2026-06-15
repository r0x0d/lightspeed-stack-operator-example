# Overall Architecture

End-to-end view of every component the operator manages and how they relate.

```mermaid
graph TB
    subgraph Cluster["OpenShift / Kubernetes Cluster"]
        subgraph NS["Namespace: lightspeed-stack"]
            USER(["👤 User / Client"])

            subgraph OP["Operator Pod"]
                AO["ansible-operator\nwatches.yaml"]
                ROLE["Ansible Role\nlightspeedstack"]
                AO --> ROLE
            end

            CR["LightspeedStack CR\nkind: LightspeedStack"]

            subgraph LS_STACK["lightspeed-stack (1…N pods)"]
                LSS["lightspeed-stack\nFastAPI / Uvicorn\nport 8080"]
            end

            subgraph LLAMA["llama-stack (1…N pods)"]
                LLS["llama-stack server\nport 8321"]
            end

            subgraph INFERENCE["Inference Backend (1…N pods)"]
                RAM["ramalama serve\nor\nvllm serve\nport 8080"]
            end

            PVC[("RWX PVC\nmodel weights")]

            JOB["model-pull Job\n(one-shot)"]

            HPA_INF["HPA\ninference"]
            HPA_LLS["HPA\nllama-stack"]
            HPA_LSS["HPA\nlightspeed-stack"]

            SVC_INF["Service\nname-inference"]
            SVC_LLS["Service\nname-llama-stack"]
            SVC_LSS["Service\nname-lightspeed-stack"]

            ROUTE["OpenShift Route\n(optional, TLS)"]
        end

        NODES["Cluster Nodes\nstatus.capacity\nnvidia.com/gpu\namd.com/gpu"]
    end

    USER -->|"HTTPS"| ROUTE
    ROUTE --> SVC_LSS
    SVC_LSS --> LS_STACK
    LSS -->|"REST"| SVC_LLS
    SVC_LLS --> LLAMA
    LLS -->|"OpenAI API"| SVC_INF
    SVC_INF --> INFERENCE
    RAM -->|"read-only"| PVC
    JOB -->|"write once"| PVC

    CR -->|"triggers"| AO
    ROLE -->|"kubectl apply"| JOB
    ROLE -->|"kubectl apply"| LS_STACK
    ROLE -->|"kubectl apply"| LLAMA
    ROLE -->|"kubectl apply"| INFERENCE
    ROLE -->|"kubectl apply"| HPA_INF
    ROLE -->|"kubectl apply"| HPA_LLS
    ROLE -->|"kubectl apply"| HPA_LSS
    ROLE -->|"list nodes"| NODES

    HPA_INF -->|"scales"| INFERENCE
    HPA_LLS -->|"scales"| LLAMA
    HPA_LSS -->|"scales"| LS_STACK

    style OP fill:#e8f4f8,stroke:#2196F3
    style INFERENCE fill:#fff3e0,stroke:#FF9800
    style LLAMA fill:#f3e5f5,stroke:#9C27B0
    style LS_STACK fill:#e8f5e9,stroke:#4CAF50
    style PVC fill:#fce4ec,stroke:#E91E63
    style JOB fill:#fff8e1,stroke:#FFC107
```

## Component responsibilities

| Component | Role | Scaled by |
|---|---|---|
| **ansible-operator** | Watches `LightspeedStack` CRs, runs the Ansible role on every event | N/A (1 replica) |
| **model-pull Job** | Downloads model weights once onto the shared PVC | N/A (one-shot) |
| **inference** (ramalama / vllm) | Serves the LLM via OpenAI-compatible REST API | HPA (CPU/memory) |
| **llama-stack** | Agentic middleware: RAG, memory, safety, tool-calling | HPA (CPU) |
| **lightspeed-stack** | User-facing API, auth, conversation cache | HPA (CPU) |
| **OpenShift Route** | External HTTPS ingress with edge TLS termination | N/A |
