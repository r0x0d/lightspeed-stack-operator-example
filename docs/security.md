> **EXPERIMENTAL — FOR REFERENCE AND LEARNING ONLY.** This is an example and
> experiment, not a production-ready operator. See the [README](../README.md).

# Security

## Threat model

| Threat | Mitigation |
|---|---|
| Unauthenticated external client calls the API | TLS-only Route + SA token auth on every request |
| Stolen client token used by attacker | Per-client SA token, revocable independently, 1-year expiry |
| Compromised inference pod calls Kubernetes API | `automountServiceAccountToken: false` on inference SA |
| Inference pod exfiltrates data over the network | NetworkPolicy: inference has no egress except DNS |
| Pod escalates privileges via writable root FS | `readOnlyRootFilesystem: true` on all containers |
| Secret value leaked in environment variables | All secrets mounted as files at mode 0400, never as env vars |
| Lateral movement between components | Deny-by-default NetworkPolicies with precise directional allow rules |
| Model weights corrupted by inference pod | PVC mounted `readOnly: true` in all inference pods |

---

## Layer 1 — External TLS (Route)

The OpenShift Route is configured with `tls.termination: edge`:

- All external traffic must use HTTPS (port 443)
- `insecureEdgeTerminationPolicy: Redirect` forces HTTP → HTTPS upgrade
- The cluster's default wildcard certificate is used unless a custom host is provided
- No client certificates are required at the Route level — authentication is handled by lightspeed-stack

---

## Layer 2 — Client authentication

### How it works

Clients (Goose, CLA, and others) authenticate by presenting a Kubernetes
`ServiceAccount` token as a `Bearer` token in the `Authorization` header:

```
Authorization: Bearer <token>
```

lightspeed-stack validates the token via the Kubernetes `TokenReview` API.
This is the same mechanism OpenShift uses for its own `k8s` auth module.

### Adding a client

Add an entry to `spec.security.clients` in the CR:

```yaml
spec:
  lightspeedStack:
    authEnabled: true     # must be true for token validation to run
  security:
    clients:
      - name: goose
        tokenExpirationSeconds: 31536000  # 1 year
      - name: cla
        tokenExpirationSeconds: 31536000
```

The operator creates:
- `ServiceAccount` `<cr-name>-client-goose`
- `Secret` `<cr-name>-client-goose-token` (type `kubernetes.io/service-account-token`)

### Distributing the token

The token is auto-populated by the Kubernetes token controller. Retrieve it:

```bash
kubectl get secret <cr-name>-client-goose-token \
  -n lightspeed-stack \
  -o jsonpath='{.data.token}' | base64 -d
```

Distribute this value out-of-band (never commit it to git).

**Goose configuration** (`~/.config/goose/config.yaml`):
```yaml
provider: openai
openai:
  api_base: https://lightspeed.apps.my-cluster.example.com
  api_key: <token>         # Bearer token goes here
```

**CLA configuration** (`~/.config/cla/config.yaml`):
```yaml
api_url: https://lightspeed.apps.my-cluster.example.com
auth_token: <token>
```

### Revoking a client

```bash
# Delete the token Secret — immediately invalidates all existing tokens
kubectl delete secret <cr-name>-client-goose-token -n lightspeed-stack

# Remove the client from the CR to clean up the ServiceAccount
kubectl patch lss my-lightspeed --type=json \
  -p '[{"op":"remove","path":"/spec/security/clients/0"}]'
```

---

## Layer 3 — East-west NetworkPolicies

When `spec.security.networkPolicy.enabled: true` (the default), the operator
creates a **deny-by-default + precise allow** set of NetworkPolicies.

### Traffic allowed

| Source | Destination | Port | Why |
|---|---|---|---|
| `openshift-ingress` namespace | lightspeed-stack | 8080 | External traffic enters here |
| Same namespace (in-cluster clients) | lightspeed-stack | 8080 | Optional in-cluster callers |
| lightspeed-stack pods | llama-stack pods | 8321 | API forwarding |
| lightspeed-stack pods | Kubernetes API | 443/6443 | TokenReview for auth |
| llama-stack pods | inference pods | 8080 | Inference calls |
| All pods | kube-dns | UDP+TCP 53 | Service discovery |

### Everything else is denied

- Inference pods cannot reach the internet (no model exfiltration)
- Inference pods cannot reach llama-stack or lightspeed-stack
- llama-stack cannot reach the internet
- No pod can reach other namespaces (except the ingress exception above)

### Disabling NetworkPolicies

Only disable if your CNI plugin does not support `NetworkPolicy` objects:

```yaml
spec:
  security:
    networkPolicy:
      enabled: false
```

---

## Layer 4 — Pod security hardening

All pods (inference, llama-stack, lightspeed-stack, model-pull Job) run with:

### Pod-level security context
```yaml
securityContext:
  runAsNonRoot: true
  runAsUser: 1001
  fsGroup: 1001
  seccompProfile:
    type: RuntimeDefault   # uses the node's default seccomp profile
```

### Container-level security context
```yaml
securityContext:
  allowPrivilegeEscalation: false
  readOnlyRootFilesystem: true   # exception: model-pull Job writes to PVC
  runAsNonRoot: true
  capabilities:
    drop: ["ALL"]
```

`readOnlyRootFilesystem: true` means only explicitly declared writable mounts work:

| Component | Writable mounts |
|---|---|
| lightspeed-stack | `/tmp` (emptyDir), `/var/lib/lightspeed-stack` (emptyDir) |
| llama-stack | `/tmp` (emptyDir, SQLite stores) |
| inference | `/tmp` (emptyDir) |
| model-pull Job | PVC at `/var/lib/ramalama` or `/var/cache/huggingface` |

### `automountServiceAccountToken`

| Component | Value | Reason |
|---|---|---|
| lightspeed-stack SA | `true` | Needs to call TokenReview API for client auth |
| llama-stack SA | `false` | No Kubernetes API calls needed |
| inference SA | `false` | No Kubernetes API calls needed |
| model-pull SA | `false` | No Kubernetes API calls needed |
| client SAs (goose, cla) | `false` | Not run as pods; token is distributed out-of-band |

---

## Layer 5 — Secrets management

### Rule: secrets are mounted as files, never as environment variables

Environment variables are visible in `kubectl describe pod`, process `/proc/environ`,
and crash dumps. Files mounted from Secrets are accessible only to the process
that opens them and are not surfaced by standard introspection tools.

### Storing credentials for the inference stack

If llama-stack needs an API key to reach the inference backend:

```bash
# 1. Create the Secret (cluster admin, out-of-band)
kubectl create secret generic my-inference-key \
  --from-literal=api-key=sk-... \
  -n lightspeed-stack
```

```yaml
# 2. Reference it in the CR
spec:
  security:
    secrets:
      inferenceApiKey:
        secretName: my-inference-key
        key: api-key       # defaults to "api-key"
```

The operator mounts the Secret into the llama-stack pod at:
```
/var/secrets/inference/api-key   (mode 0400, root FS is read-only)
```

The llama-stack process reads the file — never sees it as an env var.

### Operator never reads Secret values

The operator only manages Secret object lifecycle (`create`, `delete`).
It does not read `.data` fields. The token controller populates SA token Secrets
autonomously. User-provided credential Secrets (`inferenceApiKey`, `llamaStackApiKey`)
are passed to pods as volume references — the operator never dereferences them.

---

## Layer 6 — Operator RBAC

The operator's ClusterRole grants only what is needed:

| Resource | Verbs | Reason |
|---|---|---|
| `lightspeedstacks`, `/status`, `/finalizers` | full | Own CR management |
| `configmaps`, `services`, `pvcs`, `serviceaccounts` | full | Component resources |
| `deployments`, `jobs` | full | Workload management |
| `horizontalpodautoscalers` | full | Scaling |
| `secrets` | full | SA token Secrets lifecycle |
| `networkpolicies` | full | East-west isolation |
| `roles`, `rolebindings` | full | Client SA RBAC |
| `routes` | full | External ingress |
| `nodes` | get, list | GPU auto-detection |
| `events` | create, patch | Observability |
| `leases` | full | Leader election |

The operator does **not** have:
- `pods/exec` — cannot exec into pods
- `secrets` GET across all namespaces — ClusterRole applies only within
  the operator's watched namespaces (scoped by `WATCH_NAMESPACE`)
- `clusterroles` or `clusterrolebindings` — cannot escalate its own privileges

---

## Security checklist

```
[x] TLS termination at the Route (edge)
[x] HTTP → HTTPS redirect enforced
[x] One ServiceAccount per client (goose, cla)
[x] Tokens stored in typed Secrets, distributed out-of-band
[x] authEnabled: true required for token validation
[x] Deny-by-default NetworkPolicies on all three components
[x] Inference pods: no egress except DNS
[x] Inference pods: automountServiceAccountToken: false
[x] All inference pods mount PVC read-only
[x] readOnlyRootFilesystem: true on all containers
[x] allowPrivilegeEscalation: false on all containers
[x] capabilities: drop ALL on all containers
[x] runAsNonRoot: true on all pods and containers
[x] seccompProfile: RuntimeDefault on all pods
[x] Secrets mounted as files at mode 0400
[x] No secrets in environment variables
[x] No secrets in ConfigMaps
[x] Operator RBAC scoped to minimum needed verbs
[ ] Token rotation policy (manual today — automate with cert-manager)
[ ] Audit logging (configure OpenShift audit policy separately)
[ ] Network egress from inference to HuggingFace (consider air-gapped registry)
```
