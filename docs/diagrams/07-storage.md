# Storage & PVC Access

How model weights are stored and shared across multiple inference replicas.

## PVC lifecycle

```mermaid
stateDiagram-v2
    [*] --> Pending : Operator creates PVC\n(ReadWriteMany)

    Pending --> Bound : StorageClass provisions\nvolume (CephFS / NFS / EFS)

    Bound --> WritePhase : model-pull Job mounts\n(ReadWrite)
    WritePhase --> WritePhase : Downloading model weights\n(ramalama pull / HF snapshot)
    WritePhase --> ReadyPhase : Job exits 0\nModel fully written

    ReadyPhase --> ReadPhase : Deployment created\nN pods mount (ReadOnly)
    ReadPhase --> ReadPhase : Inference serving\n(multiple concurrent readers)

    ReadPhase --> WritePhase : spec.model changed\nnew Job hash → new Job

    ReadPhase --> Retained : CR deleted\nPVC NOT deleted by operator\n(protects cached weights)
    Retained --> [*] : Manual deletion\nkubectl delete pvc
```

## Multi-replica read pattern

```mermaid
graph TB
    subgraph Storage["Persistent Volume (CephFS / NFS / EFS)"]
        PV["Physical Volume\nmodel weights\n20–100 GiB"]
    end

    subgraph PVC["PVC: name-inference-models\nReadWriteMany"]
        PV_CLAIM["Kubernetes PVC\naccessMode: ReadWriteMany"]
    end

    PV --- PVC

    JOB["model-pull Job\nMount: ReadWrite\nWritten once"]

    subgraph PODS["Inference Deployment (N replicas)"]
        P1["Pod 1\nMount: ReadOnly"]
        P2["Pod 2\nMount: ReadOnly"]
        P3["Pod 3\nMount: ReadOnly"]
        PN["Pod N\nMount: ReadOnly"]
    end

    JOB -->|"write"| PVC
    PVC -->|"read-only"| P1
    PVC -->|"read-only"| P2
    PVC -->|"read-only"| P3
    PVC -->|"read-only"| PN

    style JOB fill:#fff8e1,stroke:#FFC107
    style PVC fill:#fce4ec,stroke:#E91E63
    style P1 fill:#e8f5e9,stroke:#4CAF50
    style P2 fill:#e8f5e9,stroke:#4CAF50
    style P3 fill:#e8f5e9,stroke:#4CAF50
    style PN fill:#e8f5e9,stroke:#4CAF50
```

## Mount path per provider

```mermaid
graph LR
    subgraph PVC_RAM["PVC (ramalama)"]
        PATH_RAM["/var/lib/ramalama\nramalama store layout\nollama/ huggingface/ oci/"]
    end

    subgraph PVC_VLLM["PVC (vllm)"]
        PATH_VLLM["/var/cache/huggingface\nHuggingFace cache layout\nmodels--org--name/snapshots/..."]
    end

    JOB_RAM["model-pull Job\n(ramalama)"]
    POD_RAM["inference Pod\n(ramalama)\nmount readOnly: true"]

    JOB_VLLM["model-pull Job\n(vllm)"]
    POD_VLLM["inference Pod\n(vllm)\nmount readOnly: true"]

    JOB_RAM -->|"write"| PVC_RAM
    PVC_RAM -->|"read"| POD_RAM

    JOB_VLLM -->|"write"| PVC_VLLM
    PVC_VLLM -->|"read"| POD_VLLM
```

## AccessMode decision

```mermaid
flowchart LR
    SPEC{{"spec.inferenceProvider\n.storage.accessMode"}}

    SPEC -->|"ReadWriteMany\n(default)"| RWX["PVC accessMode:\nReadWriteMany\n\nRequires RWX StorageClass\nCephFS / NFS / EFS / AzureFile\n\nSupports: 1…N replicas"]

    SPEC -->|"ReadWriteOnce"| RWO["PVC accessMode:\nReadWriteOnce\n\nWorks with any StorageClass\nIncluding gp2 / gp3 / standard\n\nSupports: 1 replica ONLY"]

    RWX -->|"safe for"| MULTI["maxReplicas > 1\n✅"]
    RWO -->|"safe for"| SINGLE["maxReplicas = 1\n✅"]
    RWO -->|"unsafe for"| FAIL_MULTI["maxReplicas > 1\n❌ Pod scheduling failure\n(only 1 node can bind RWO)"]

    style RWX fill:#e8f5e9,stroke:#4CAF50
    style RWO fill:#fff3e0,stroke:#FF9800
    style FAIL_MULTI fill:#ffebee,stroke:#f44336
    style MULTI fill:#e8f5e9,stroke:#4CAF50
    style SINGLE fill:#e8f5e9,stroke:#4CAF50
```

## StorageClass compatibility

```mermaid
graph TD
    subgraph RWX_CLASSES["ReadWriteMany StorageClasses"]
        C1["ocs-storagecluster-cephfs\nOpenShift / ODF"]
        C2["nfs-client\nNFS provisioner"]
        C3["efs-sc\nAWS EKS + EFS CSI"]
        C4["azurefile\nAzure AKS"]
        C5["standard-rwx\nGKE Filestore"]
    end

    subgraph RWO_CLASSES["ReadWriteOnce StorageClasses\n(single replica only)"]
        D1["gp2 / gp3\nAWS EBS"]
        D2["managed-premium\nAzure Disk"]
        D3["standard / ssd\nGKE PD"]
        D4["ocs-storagecluster-ceph-rbd\nOpenShift Ceph RBD"]
    end

    PVC_RWX["PVC\naccessMode: ReadWriteMany"]
    PVC_RWO["PVC\naccessMode: ReadWriteOnce"]

    C1 & C2 & C3 & C4 & C5 --> PVC_RWX
    D1 & D2 & D3 & D4 --> PVC_RWO

    style PVC_RWX fill:#e8f5e9,stroke:#4CAF50
    style PVC_RWO fill:#fff3e0,stroke:#FF9800
```
