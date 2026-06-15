# Model-Pull Job Flow

How the operator ensures model weights are on disk exactly once before
any inference pod starts, regardless of the replica count.

## Task flow (`tasks/model_pull_job.yml`)

```mermaid
flowchart TD
    START(["model_pull_job.yml called\n(from ramalama.yml or vllm.yml)"])

    START --> HASH["Compute Job name\nname = cr-name-model-pull-MD5\nMD5 = hash(provider_type + ':' + model)"]

    HASH --> LOOKUP["k8s_info: fetch existing Job\nby that name"]

    LOOKUP --> EXISTS{{"Job exists AND\nstatus.succeeded >= 1?"}}

    EXISTS -->|"yes → model already on disk"| SKIP(["⏭ Skip — nothing to do\nreturn to caller"])

    EXISTS -->|"no → first run or model changed"| PVC["Ensure PVC exists\nReadWriteMany\nsize from spec.storage.size"]

    PVC --> CREATE["Create Job\n(model_pull_job.yaml.j2)"]

    CREATE --> WAIT["Poll Job status\nevery 30 s\nmax 80 retries (~40 min)"]

    WAIT --> DONE{{"succeeded >= 1?"}}

    DONE -->|"yes"| SUCCESS(["✅ Model on PVC\nreturn to caller\nDeployment will be created next"])

    DONE -->|"no (timeout / backoff exhausted)"| FAIL(["❌ fail task\nEmit kubectl logs command\nfor operator to investigate"])

    style START fill:#e3f2fd,stroke:#2196F3
    style SKIP fill:#f5f5f5,stroke:#9E9E9E
    style SUCCESS fill:#e8f5e9,stroke:#4CAF50
    style FAIL fill:#ffebee,stroke:#f44336
```

## Job lifecycle

```mermaid
sequenceDiagram
    participant OP as Operator (Ansible)
    participant K8S as Kubernetes API
    participant JOB as model-pull Pod
    participant PVC as RWX PVC

    OP->>K8S: Ensure PVC (ReadWriteMany)
    K8S-->>OP: PVC Bound

    OP->>K8S: Create Job (backoffLimit=3)
    K8S->>JOB: Schedule Pod

    JOB->>PVC: Mount (ReadWrite)
    JOB->>JOB: ramalama pull <model>\nor\nhuggingface_hub.snapshot_download()
    JOB->>PVC: Write model weights
    JOB-->>K8S: Exit 0 → status.succeeded = 1

    K8S-->>OP: Job.status.succeeded >= 1
    Note over OP: Poll loop exits

    OP->>K8S: Create Deployment (N replicas)
    K8S->>K8S: Schedule N inference Pods

    Note over K8S: Each pod mounts PVC read-only
    K8S-->>PVC: Mount (ReadOnly) × N
```

## Idempotency — what happens when the model changes

```mermaid
stateDiagram-v2
    [*] --> NoJob : First apply

    NoJob --> JobRunning : Operator creates Job
    JobRunning --> JobComplete : Model downloaded

    JobComplete --> JobComplete : Same model\nreconcile fired\n→ skip (already done)

    JobComplete --> NewJobRunning : spec.model changed\n→ new hash → new Job name\n→ old Job stays (Completed)
    NewJobRunning --> NewJobComplete : New model downloaded

    NewJobComplete --> [*]

    JobRunning --> JobFailed : Pod failed 3×
    JobFailed --> [*] : Operator task fails\nwith diagnostics
```

## Model-pull command per provider

```mermaid
graph LR
    subgraph Providers
        R["provider: ramalama"]
        V["provider: vllm"]
    end

    subgraph Commands["Pull command in Job container"]
        RC["ramalama pull &lt;model&gt;\ne.g. ramalama pull ollama://granite-code:3b"]
        VC["python -c\nhuggingface_hub.snapshot_download(repo_id=model)\ne.g. meta-llama/Llama-3.2-1B-Instruct"]
    end

    subgraph Destination["Written to PVC mount"]
        RM["/var/lib/ramalama/\n(ramalama store format)"]
        VM["/var/cache/huggingface/\n(HuggingFace cache layout)"]
    end

    R --> RC --> RM
    V --> VC --> VM
```
