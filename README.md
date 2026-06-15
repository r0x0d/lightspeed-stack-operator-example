# lightspeed-stack-operator-example

> **EXPERIMENTAL — FOR REFERENCE AND LEARNING ONLY**
>
> This repository is an **example and experiment**. It is not a production-ready
> operator, not an official Red Hat product, and is not supported. It is intended
> to demonstrate concepts and serve as a starting point for exploration. Use it
> at your own risk and do not deploy it in production environments without
> thorough review and adaptation.

## What this is

An Ansible-based Kubernetes Operator built with the
[Operator SDK](https://sdk.operatorframework.io/) that manages a three-tier
Red Hat Lightspeed AI stack:

```
User (HTTPS) → OpenShift Route
    → lightspeed-stack (FastAPI, port 8080)   — user-facing API, auth, conversation cache
        → llama-stack (port 8321)              — agentic middleware: RAG, memory, safety
            → inference backend (port 8080)    — local LLM via ramalama or vllm
                → RWX PVC                      — shared model weights
```

It introduces a single custom resource — `LightspeedStack` (short name: `lss`) —
and reconciles the inference server, middleware, user-facing API, persistent
storage, horizontal autoscalers, security policies, and optional external access.

## Quick start

```bash
# Install CRDs
make install

# Run the operator locally (against current kubeconfig context)
make run

# Apply the sample CR
make sample-apply

# Deploy operator + CRDs to the cluster
make deploy IMG=<your-image>
```

See `make help` for all available targets.

## Documentation

- [`docs/architecture.md`](docs/architecture.md) — file reference and architecture overview
- [`docs/inference-providers.md`](docs/inference-providers.md) — ramalama vs. vllm, GPU detection
- [`docs/scaling.md`](docs/scaling.md) — HPA, storage, and scaling guide
- [`docs/security.md`](docs/security.md) — six-layer security model
- [`docs/diagrams/`](docs/diagrams/) — Mermaid diagrams for every major flow

## Examples

- [`examples/openshift-operator/`](examples/openshift-operator/) — minimal `LightspeedStack` CR
- [`examples/ansible-only/`](examples/ansible-only/) — deploy without the operator (standalone Ansible playbook)
- [`config/samples/`](config/samples/) — annotated CRs for dev, NVIDIA GPU, and AMD GPU / vllm setups
