# Security Architecture

## Full security boundary map

```mermaid
graph TB
    subgraph INTERNET["External (off-cluster)"]
        GOOSE["🪿 Goose\n(developer laptop)"]
        CLA["💻 CLA\n(developer laptop)"]
        OTHER["⚙ Other clients\n(future)"]
    end

    subgraph OCP["OpenShift Cluster"]
        subgraph INGRESS_NS["openshift-ingress namespace"]
            ROUTER["HAProxy Router\nTLS termination\nport 443"]
        end

        subgraph NS["lightspeed-stack namespace"]
            subgraph AUTH["Authentication layer"]
                SA_GOOSE["ServiceAccount\nname-client-goose"]
                SA_CLA["ServiceAccount\nname-client-cla"]
                TOK_GOOSE["Secret\nname-client-goose-token\ntype: k8s SA token"]
                TOK_CLA["Secret\nname-client-cla-token\ntype: k8s SA token"]
            end

            subgraph LS["lightspeed-stack pods\nSA: name-lightspeed-stack\nautomountSAToken: true"]
                LSS_POD["lightspeed-stack\nreadOnlyRootFilesystem: true\nrunAsNonRoot: true\ncaps: ALL dropped"]
            end

            subgraph LLS["llama-stack pods\nSA: name-llama-stack\nautomountSAToken: false"]
                LLS_POD["llama-stack\nreadOnlyRootFilesystem: true\nrunAsNonRoot: true\ncaps: ALL dropped"]
            end

            subgraph INF["inference pods\nSA: name-inference\nautomountSAToken: false"]
                INF_POD["ramalama / vllm\nreadOnlyRootFilesystem: true\nrunAsNonRoot: true\ncaps: ALL dropped"]
            end

            subgraph JOB["model-pull Job\nSA: name-model-pull\nautomountSAToken: false"]
                JOB_POD["model-pull\nrunAsNonRoot: true\ncaps: ALL dropped"]
            end

            PVC[("RWX PVC\nmodel weights")]

            subgraph NP["NetworkPolicies (deny-by-default)"]
                NP1["inference: allow ingress\nfrom llama-stack:port only"]
                NP2["llama-stack: allow ingress\nfrom lightspeed-stack:port only"]
                NP3["lightspeed-stack: allow ingress\nfrom openshift-ingress ns only"]
                NP4["egress: DNS + upstream only\nfor each component"]
            end

            KAPI["Kubernetes API\n(TokenReview)"]
        end
    end

    GOOSE -->|"Bearer token from\nname-client-goose-token\nHTTPS :443"| ROUTER
    CLA -->|"Bearer token from\nname-client-cla-token\nHTTPS :443"| ROUTER
    OTHER -->|"Bearer token\nHTTPS :443"| ROUTER

    ROUTER -->|"HTTP :8080\n(within cluster)"| LS
    LSS_POD -->|"TokenReview\n(validates Bearer token)"| KAPI
    LSS_POD -->|"HTTP :8321\nNetworkPolicy enforced"| LLS
    LLS_POD -->|"HTTP :8080\nNetworkPolicy enforced"| INF
    JOB_POD -->|"write (once)"| PVC
    INF_POD -->|"read-only"| PVC

    SA_GOOSE -.->|"token stored in"| TOK_GOOSE
    SA_CLA -.->|"token stored in"| TOK_CLA

    style INTERNET fill:#ffebee,stroke:#f44336
    style AUTH fill:#e8f5e9,stroke:#4CAF50
    style NP fill:#fff3e0,stroke:#FF9800
    style LS fill:#e3f2fd,stroke:#2196F3
    style LLS fill:#f3e5f5,stroke:#9C27B0
    style INF fill:#fff8e1,stroke:#FFC107
    style JOB fill:#fce4ec,stroke:#E91E63
```

## Client authentication flow

```mermaid
sequenceDiagram
    actor Dev as Developer (Goose / CLA)
    participant OS as OpenShift Admin
    participant OP as Operator
    participant K8S as Kubernetes API
    participant LSS as lightspeed-stack

    Note over OS,OP: One-time setup (apply CR with client entry)
    OS->>OP: kubectl apply LightspeedStack\n(spec.security.clients: [{name: goose}])
    OP->>K8S: Create ServiceAccount name-client-goose
    OP->>K8S: Create Secret name-client-goose-token\n(type: k8s SA token)
    K8S-->>OP: Token controller populates .data.token

    Note over OS,Dev: Out-of-band token distribution
    OS->>Dev: kubectl get secret name-client-goose-token\n-o jsonpath='{.data.token}' | base64 -d\n→ distribute securely

    Note over Dev,LSS: Runtime request
    Dev->>LSS: POST /v1/query\nAuthorization: Bearer <token>
    LSS->>K8S: TokenReview (validate token)
    K8S-->>LSS: Valid: ServiceAccount name-client-goose
    LSS-->>Dev: 200 OK (inference response)
```

## NetworkPolicy traffic matrix

```mermaid
graph LR
    subgraph ALLOWED["✅ Allowed traffic"]
        A1["Internet → Route :443"]
        A2["Router → lightspeed-stack :8080"]
        A3["lightspeed-stack → llama-stack :8321"]
        A4["llama-stack → inference :8080"]
        A5["All pods → kube-dns :53"]
        A6["lightspeed-stack → K8S API :443/6443"]
        A7["model-pull Job → PVC (write)"]
        A8["inference pods → PVC (read-only)"]
    end

    subgraph BLOCKED["❌ Blocked traffic (deny-by-default)"]
        B1["inference → Internet"]
        B2["inference → llama-stack (wrong direction)"]
        B3["inference → lightspeed-stack"]
        B4["llama-stack → Internet"]
        B5["llama-stack → lightspeed-stack (wrong direction)"]
        B6["lightspeed-stack → inference (direct, skips llama-stack)"]
        B7["Any pod → other namespaces\n(except openshift-ingress → LSS)"]
    end

    style ALLOWED fill:#e8f5e9,stroke:#4CAF50
    style BLOCKED fill:#ffebee,stroke:#f44336
```

## ServiceAccount inventory

```mermaid
graph TD
    subgraph SAs["ServiceAccounts created by operator"]
        SA_LS["name-lightspeed-stack\nautomountSAToken: true\n(needs TokenReview API)"]
        SA_LL["name-llama-stack\nautomountSAToken: false"]
        SA_INF["name-inference\nautomountSAToken: false"]
        SA_MP["name-model-pull\nautomountSAToken: false"]
        SA_G["name-client-goose\nautomountSAToken: false"]
        SA_C["name-client-cla\nautomountSAToken: false"]
    end

    subgraph Tokens["Token Secrets"]
        T_G["name-client-goose-token\ntype: k8s SA token\n(distributed to Goose config)"]
        T_C["name-client-cla-token\ntype: k8s SA token\n(distributed to CLA config)"]
    end

    SA_G --> T_G
    SA_C --> T_C
```

## Pod security context per component

```mermaid
graph LR
    subgraph PSC["Pod security context (all components)"]
        R1["runAsNonRoot: true"]
        R2["runAsUser: 1001"]
        R3["fsGroup: 1001"]
        R4["seccompProfile: RuntimeDefault"]
    end

    subgraph CSC["Container security context (all containers)"]
        C1["allowPrivilegeEscalation: false"]
        C2["readOnlyRootFilesystem: true\n(except model-pull Job)"]
        C3["runAsNonRoot: true"]
        C4["capabilities.drop: ALL"]
    end

    subgraph WRITABLE["Writable mounts (emptyDir only)"]
        W1["lightspeed-stack: /tmp, /var/lib/lightspeed-stack"]
        W2["llama-stack: /tmp"]
        W3["inference: /tmp"]
        W4["model-pull: PVC (write, one-time only)"]
    end
```

## Secret mounting (never env vars)

```mermaid
graph LR
    subgraph K8S_SECRETS["Kubernetes Secrets\n(managed by cluster admin)"]
        S1["my-llama-api-key\ndata:\n  api-key: &lt;base64&gt;"]
        S2["my-inference-api-key\ndata:\n  api-key: &lt;base64&gt;"]
    end

    subgraph CR["CR spec.security.secrets"]
        CR1["llamaStackApiKey:\n  secretName: my-llama-api-key\n  key: api-key"]
        CR2["inferenceApiKey:\n  secretName: my-inference-api-key\n  key: api-key"]
    end

    subgraph MOUNTS["Mounted as files (mode 0400)"]
        M1["lightspeed-stack pod\n/var/secrets/llama/api-key"]
        M2["llama-stack pod\n/var/secrets/inference/api-key"]
    end

    subgraph NEVER["❌ Never done"]
        N1["env:\n  - name: API_KEY\n    value: secret123"]
        N2["env:\n  - name: API_KEY\n    valueFrom:\n      secretKeyRef: ..."]
    end

    CR1 --> S1 --> M1
    CR2 --> S2 --> M2

    style NEVER fill:#ffebee,stroke:#f44336
    style MOUNTS fill:#e8f5e9,stroke:#4CAF50
```
