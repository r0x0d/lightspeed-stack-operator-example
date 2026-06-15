# Network & Service Mesh

How traffic flows through the stack from an external client to the LLM.

## Request path (happy path)

```mermaid
sequenceDiagram
    actor User
    participant Route as OpenShift Route\n(TLS edge termination)
    participant LSS as lightspeed-stack Service\nClusterIP
    participant LSS_POD as lightspeed-stack Pod(s)
    participant LLS as llama-stack Service\nClusterIP
    participant LLS_POD as llama-stack Pod(s)
    participant INF as inference Service\nClusterIP
    participant INF_POD as ramalama / vllm Pod(s)

    User->>Route: HTTPS POST /v1/query
    Route->>LSS: HTTP (TLS terminated)
    LSS->>LSS_POD: round-robin to any pod
    LSS_POD->>LLS: HTTP POST (inference request)
    LLS->>LLS_POD: round-robin to any pod
    LLS_POD->>INF: OpenAI POST /v1/chat/completions
    INF->>INF_POD: round-robin to any pod
    INF_POD-->>LLS_POD: streamed tokens
    LLS_POD-->>LSS_POD: agentic response
    LSS_POD-->>User: JSON / SSE response
```

## Service topology

```mermaid
graph TB
    subgraph External
        USER(["👤 User"])
    end

    subgraph OCP["OpenShift Ingress"]
        ROUTE["Route\nname-lightspeed-stack\nhost: *.apps.cluster\nTLS: edge\nport: 443 → 8080"]
    end

    subgraph NS["Namespace: lightspeed-stack"]
        subgraph SVC_LAYER["Services (ClusterIP)"]
            SVC_LSS["name-lightspeed-stack\nport: 8080"]
            SVC_LLS["name-llama-stack\nport: 8321"]
            SVC_INF["name-inference\nport: 8080"]
        end

        subgraph POD_LSS["lightspeed-stack pods"]
            LSS1["pod 1\n:8080"]
            LSS2["pod 2\n:8080"]
            LSSN["pod N\n:8080"]
        end

        subgraph POD_LLS["llama-stack pods"]
            LLS1["pod 1\n:8321"]
            LLS2["pod 2\n:8321"]
            LLSM["pod M\n:8321"]
        end

        subgraph POD_INF["inference pods"]
            INF1["pod 1\n:8080"]
            INF2["pod 2\n:8080"]
            INFK["pod K\n:8080"]
        end
    end

    USER -->|"HTTPS :443"| ROUTE
    ROUTE -->|"HTTP :8080"| SVC_LSS

    SVC_LSS -->|"iptables\nround-robin"| LSS1
    SVC_LSS --> LSS2
    SVC_LSS --> LSSN

    LSS1 & LSS2 & LSSN -->|"HTTP :8321"| SVC_LLS

    SVC_LLS -->|"iptables\nround-robin"| LLS1
    SVC_LLS --> LLS2
    SVC_LLS --> LLSM

    LLS1 & LLS2 & LLSM -->|"OpenAI API\nHTTP :8080"| SVC_INF

    SVC_INF -->|"iptables\nround-robin"| INF1
    SVC_INF --> INF2
    SVC_INF --> INFK

    style ROUTE fill:#e3f2fd,stroke:#2196F3
    style SVC_LSS fill:#e8f5e9,stroke:#4CAF50
    style SVC_LLS fill:#f3e5f5,stroke:#9C27B0
    style SVC_INF fill:#fff3e0,stroke:#FF9800
```

## Service DNS names

All services follow the pattern `<cr-name>-<component>.<namespace>.svc.cluster.local`.

```mermaid
graph LR
    subgraph DNS["Kubernetes DNS"]
        D1["name-inference\n.namespace.svc.cluster.local\n→ inference pods"]
        D2["name-llama-stack\n.namespace.svc.cluster.local\n→ llama-stack pods"]
        D3["name-lightspeed-stack\n.namespace.svc.cluster.local\n→ lightspeed-stack pods"]
    end

    subgraph Consumers["Who resolves each name"]
        C1["llama-stack ConfigMap\nrun.yaml:\nurl: http://name-inference:8080/v1"]
        C2["lightspeed-stack ConfigMap\nlightspeed-stack.yaml:\nurl: http://name-llama-stack:8321"]
        C3["OpenShift Route\nbackend: name-lightspeed-stack:8080"]
    end

    C1 --> D1
    C2 --> D2
    C3 --> D3
```

## Port map

```mermaid
graph LR
    subgraph Ports["Ports by component"]
        P_ROUTE["Route\n:443 (HTTPS external)"]
        P_LSS["lightspeed-stack Service\n:8080"]
        P_LLS["llama-stack Service\n:8321"]
        P_INF["inference Service\n:8080"]
        P_OP["operator health\n:6789 /healthz /readyz"]
    end

    P_ROUTE --> P_LSS
    P_LSS --> P_LLS
    P_LLS --> P_INF
```

## What changes between CR instances in the same namespace

Two `LightspeedStack` CRs (`dev` and `prod`) coexist without collision
because every resource name is prefixed with the CR name:

```mermaid
graph TB
    subgraph NS["Same Namespace"]
        subgraph DEV["CR: dev"]
            DSVC1["dev-inference :8080"]
            DSVC2["dev-llama-stack :8321"]
            DSVC3["dev-lightspeed-stack :8080"]
            DPVC["dev-inference-models PVC"]
        end

        subgraph PROD["CR: prod"]
            PSVC1["prod-inference :8080"]
            PSVC2["prod-llama-stack :8321"]
            PSVC3["prod-lightspeed-stack :8080"]
            PPVC["prod-inference-models PVC"]
        end
    end

    style DEV fill:#e3f2fd,stroke:#2196F3
    style PROD fill:#e8f5e9,stroke:#4CAF50
```
