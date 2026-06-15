# Scaling & HPA

## HPA decision logic (`tasks/hpa.yml`)

```mermaid
flowchart TD
    START(["hpa.yml called\nwith _hpa_min, _hpa_max"])

    START --> CMP{{"maxReplicas > minReplicas?"}}

    CMP -->|"no → static scaling"| DEL["Delete HPA\nstate: absent\nautoscaling/v2"]
    CMP -->|"yes → autoscaling"| CREATE["Create / update HPA\nstate: present\nautoscaling/v2"]

    DEL --> STATIC["Deployment.spec.replicas\n= minReplicas\n(set at Deployment creation)"]

    CREATE --> HPA["HPA object\nscaleTargetRef: Deployment\nminReplicas / maxReplicas\nmetrics: CPU (always)\n+ memory (if configured)"]

    HPA --> BEHAVIOR["behavior:\n  scaleUp:\n    stabilizationWindowSeconds: 0\n    Percent 100 / 60s\n  scaleDown:\n    stabilizationWindowSeconds: 300\n    Pods 1 / 60s"]

    STATIC --> END(["return"])
    BEHAVIOR --> END

    style START fill:#e3f2fd,stroke:#2196F3
    style END fill:#e8f5e9,stroke:#4CAF50
    style DEL fill:#fff3e0,stroke:#FF9800
    style CREATE fill:#e8f5e9,stroke:#4CAF50
```

## Scale-out vs scale-in behaviour

```mermaid
gantt
    title HPA scaling timeline (inference under load spike)
    dateFormat  HH:mm
    axisFormat  %H:%M

    section CPU load
    Normal load (30%)        : done,    00:00, 00:10
    Load spike (95%)         : crit,    00:10, 00:30
    Sustained high (85%)     : active,  00:30, 00:50
    Load drops (20%)         : done,    00:50, 01:20

    section Replica count
    2 replicas               : done,    00:00, 00:10
    Scale-out begins (0s window) : milestone, 00:10, 00:10
    4 replicas               : active,  00:10, 00:11
    8 replicas               : active,  00:11, 00:12
    Stabilised at 10         : done,    00:12, 00:50
    Scale-in window (5 min)  : crit,    00:50, 00:55
    9 replicas               : active,  00:55, 00:56
    Down 1/min...            : active,  00:56, 01:14
    Back to 2 replicas       : done,    01:14, 01:20
```

## Three independent HPAs

```mermaid
graph TD
    subgraph HPAs["HorizontalPodAutoscalers"]
        HPA_INF["HPA: name-inference\nmin → max\ntarget CPU%\n± memory%"]
        HPA_LLS["HPA: name-llama-stack\nmin → max\ntarget CPU%"]
        HPA_LSS["HPA: name-lightspeed-stack\nmin → max\ntarget CPU%"]
    end

    subgraph Deployments
        DEP_INF["Deployment\nname-inference\n(ramalama / vllm)"]
        DEP_LLS["Deployment\nname-llama-stack"]
        DEP_LSS["Deployment\nname-lightspeed-stack"]
    end

    HPA_INF -->|"scales"| DEP_INF
    HPA_LLS -->|"scales"| DEP_LLS
    HPA_LSS -->|"scales"| DEP_LSS

    DEP_INF -->|"≥ 1 pod"| INF_PODS["inference pod 1\ninference pod 2\n...\ninference pod N"]
    DEP_LLS -->|"≥ 1 pod"| LLS_PODS["llama-stack pod 1\n...\nllama-stack pod M"]
    DEP_LSS -->|"≥ 1 pod"| LSS_PODS["lightspeed-stack pod 1\n...\nlightspeed-stack pod K"]
```

## Topology spread — inference pods across GPU nodes

```mermaid
graph TB
    subgraph NODE1["GPU Node 1"]
        P1["inference pod 1\nnvidia.com/gpu: 1"]
    end
    subgraph NODE2["GPU Node 2"]
        P2["inference pod 2\nnvidia.com/gpu: 1"]
    end
    subgraph NODE3["GPU Node 3"]
        P3["inference pod 3\nnvidia.com/gpu: 1"]
    end
    subgraph NODE4["GPU Node 4"]
        P4["inference pod 4\nnvidia.com/gpu: 1"]
    end

    SVC["Service: name-inference\ntype: ClusterIP\nround-robin across all pods"]

    SVC --> P1
    SVC --> P2
    SVC --> P3
    SVC --> P4

    SPREAD["topologySpreadConstraints\nmaxSkew: 1\ntopologyKey: kubernetes.io/hostname\nwhenUnsatisfiable: ScheduleAnyway"]
    SPREAD -.->|"enforces spread"| NODE1
    SPREAD -.->|"enforces spread"| NODE2
    SPREAD -.->|"enforces spread"| NODE3
    SPREAD -.->|"enforces spread"| NODE4

    style SVC fill:#e8f4f8,stroke:#2196F3
    style SPREAD fill:#fff8e1,stroke:#FFC107
```

## CR scaling fields reference

```mermaid
graph LR
    subgraph CR["LightspeedStack CR"]
        IP["spec.inferenceProvider.scaling\n• minReplicas (default 1)\n• maxReplicas (default 1)\n• targetCPUUtilizationPercentage (default 80)\n• targetMemoryUtilizationPercentage (optional)"]
        LL["spec.llamaStack.scaling\n• minReplicas\n• maxReplicas\n• targetCPUUtilizationPercentage"]
        LS["spec.lightspeedStack.scaling\n• minReplicas\n• maxReplicas\n• targetCPUUtilizationPercentage"]
    end

    subgraph Rule["HPA creation rule"]
        RULE["maxReplicas > minReplicas\n→ HPA created\n\nmaxReplicas == minReplicas\n→ HPA deleted\n   Deployment.replicas = min"]
    end

    IP --> RULE
    LL --> RULE
    LS --> RULE
```
