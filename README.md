# Verified Delivery Platform

A GitOps platform that only runs images it can prove are ours, and takes a bad release back out of production without a human. It builds from nothing on a laptop with one command and costs nothing to run.

**Stack:** Terraform, Kubernetes (kind), Argo CD, Argo Rollouts, Kyverno, Cosign, Trivy, Prometheus, Grafana, GitHub Actions, Python

![Grafana during a faulty release: version 1.2 gets one pod, returns about 32% errors, and is removed while 1.1 keeps serving](docs/images/faulty-release.png)

*A real run. Version 1.1 replaces 1.0 in steps. Version 1.2 is signed, scanned and faulty: it gets one pod out of four, fails the release gate, and is removed.*

## The problem

Most delivery pipelines check a release once, in CI, and then trust it. That leaves two gaps:

1. **The cluster runs whatever it is told to.** Anyone with deploy access, or a stolen CI token, can run an image that never went through the pipeline.
2. **A clean scan does not mean a good release.** Signed, vulnerability-free code can still return errors to customers.

This project closes both. Admission checks evidence for every image, and live error rates decide whether a release continues.

## Results

Measured on a 12-thread laptop with 8 GB given to Docker. Full output: [docs/evidence/verify.txt](docs/evidence/verify.txt).

| What | Result |
| --- | --- |
| Live security and delivery tests | 17 of 17 pass |
| Faulty release (30% errors injected) detected and aborted | 60 s, no human action |
| Pods that ever ran the faulty version | 1 of 4 |
| Failed requests over the 5 minutes around the incident | 1.6% |
| Healthy release promoted through two gates | 152 s |
| Deleted Service restored from Git | under 4 s |
| Empty machine to running platform | 5 min 43 s (base images already pulled) |

## Architecture

```mermaid
flowchart TB
  dev([Engineer]) --> build["<b>Build</b><br/>unit tests → Trivy scan gate →<br/>Cosign signature + SBOM attestation"]
  build -->|image, signature, SBOM| registry[(Registry)]
  build -->|new digest| git[(Deployment repo)]
  tf["<b>Terraform</b><br/>cluster, registry, git server,<br/>Argo CD, trusted public key"]

  subgraph cluster [Kubernetes]
    argo[Argo CD] --> rollouts[Argo Rollouts]
    rollouts -->|creates pods| kyverno{{Kyverno admission}}
    subgraph tenant [demo namespace: default deny network, restricted pods]
      canary[Canary pod]
      stable[Stable pods]
    end
    kyverno -->|admit or reject| canary
    kyverno -->|admit or reject| stable
    canary -->|metrics| prom[(Prometheus)]
    prom -->|error ratio, p95:<br/>promote or abort| rollouts
  end

  git -->|pull| argo
  registry -.->|signature, SBOM| kyverno
  tf -.->|trust root| kyverno
```

**Terraform** owns only what must exist before GitOps can run. **Argo CD** owns everything after that, in ordered waves: add-ons, then guardrails, then workloads.

| Layer | Control | Where |
| --- | --- | --- |
| Image origin | Signature by the trusted key and a signed CycloneDX SBOM | [policy-verify-images.yaml](gitops/guardrails/policy-verify-images.yaml) |
| Image source | One registry, sha256 digests only, no debug containers | [policy-trusted-images.yaml](gitops/guardrails/policy-trusted-images.yaml) |
| Release safety | Error ratio and p95 latency measured on canary pods only | [release-gate.yaml](gitops/guardrails/release-gate.yaml) |
| Gate stays in place | Policy rejects a Rollout without the gate | [policy-rollout-gate.yaml](gitops/guardrails/policy-rollout-gate.yaml) |
| Tenant limits | Argo CD project with an allow-list of kinds, one namespace | [projects.yaml](infra/terraform/charts/root-app/templates/projects.yaml) |
| Network and pods | Default deny, Pod Security `restricted` | [network-policies.yaml](gitops/guardrails/network-policies.yaml) |
| Reliability | 99.5% SLO, multi-window burn-rate alerts, unit tested | [slo-rules.yaml](gitops/guardrails/slo-rules.yaml) |

## Run it

You need Docker with about 6 GB of memory available, and bash (Git Bash on Windows). Every other tool runs in a pinned container.

```bash
./platform.sh up         # creates everything, generates .env and a signing key
./platform.sh verify     # runs the 17 live tests, about 5 minutes
./platform.sh down       # removes everything
```

Try the incident yourself, with the dashboard open at <http://localhost:13000/d/release-health>:

```bash
./platform.sh release 2.0.0                    # healthy, promoted
./platform.sh release 2.1.0 --fault-rate 0.3   # signed and scanned, but broken
./platform.sh status                           # Rollout is Degraded, old version still serving
./platform.sh rollback                         # git revert, back to Healthy
```

`./platform.sh help` lists every command. `./platform.sh lint` runs the same static checks as CI.

## Verification

`verify` attacks the running cluster. Each negative test also checks the *reason* for the rejection, so a pod refused for an unrelated cause counts as a failure.

- **Rejected at admission:** unsigned image, image signed with another key, signed image without an SBOM, unsigned init container, mutable tag, other registry, root container
- **Tenant isolation:** no internet egress, no unapproved calls to the API, no `kubectl debug` injection, no removing the release gate
- **Delivery:** drift is reverted, a healthy release is promoted, a faulty one is aborted, a Git revert recovers

Static checks cover unit tests, shellcheck, actionlint, Terraform validation, manifest schemas, 8 policy tests, 5 alert rule tests, misconfiguration scanning and secret scanning.

> **CI status:** the workflows in [.github/workflows](.github/workflows) pass actionlint, and call the same script that produced the results above. They have not run on GitHub yet.

## Trade-offs

| Decision | Why | Cost |
| --- | --- | --- |
| Admission fails closed | A security control that opens on failure is optional | Kyverno runs one replica here, so an outage blocks new tenant pods. Production needs three. |
| Canary by pod count, no service mesh | Far less to operate | Steps can be no finer than one pod (25%) |
| Local key pair in the cluster, keyless in the release workflow | Works offline and publishes nothing to a public log | A key to protect and rotate. With a public repo, admission should trust the workflow identity instead. |
| Trusted key delivered by Terraform, not Git | Merging a manifest cannot change who is trusted | Rotation is an infrastructure change |
| Abort does not edit Git | Automation that writes to Git hides what happened | Git names the bad version until someone runs `rollback`, and Argo CD shows Degraded until then |
| kind instead of AKS | Free, disposable, and testable in CI | No cloud identity, load balancer or multi-zone behaviour |

**Known limits:** one node, no Alertmanager receiver, no branch protection on the local git server. Tenant and guardrail manifests share a repository, so a real team needs CODEOWNERS on `gitops/guardrails`. The release gate is enforced on Rollouts only: the tenant project also allows Deployments, for the load generator, so a team could ship through a Deployment without a canary. Image signature checks still apply there. Argo CD and Grafana are set up for localhost (no TLS, anonymous read-only Grafana) and must not be exposed to the internet as they are. Terraform state holds the registry key and the Grafana password, so it stays local and gitignored.

## What broke while building it

- **Kyverno 1.20 removed `ClusterPolicy`.** Policies written for older versions stay in the cluster but are no longer enforced. These use the current CEL policy types, and live tests prove that they block.
- **A signature check that missed init containers.** The first version only looked at `containers`. An unsigned init container would have run. It is now covered, with a test.
- **Argo CD kept retrying a broken commit.** A failed sync stays on the revision it started with, so the pushed fix was ignored. `retry.refresh: true` solves it.
- **A lint step that could not fail.** `shellcheck && echo ok` does not trip `set -e`. I found it because warnings were printed and the run continued.

## Cost and teardown

**$0.** No cloud account is used. The running platform needs about 4 GB of memory.

`./platform.sh down` removes the cluster, containers, volumes, network and built images. It keeps `keys/` and `.env`, and leaves the public base images in the Docker cache. The project has its own Docker network and kubeconfig, so it does not touch other clusters or `~/.kube/config`.

## Layout

```text
platform.sh         single entry point
toolbox/            pinned tools, verified by checksum
infra/terraform/    cluster, registry with private CA, git server, trust root, Argo CD
gitops/root/        app of apps
gitops/guardrails/  policies, network rules, release gate, SLOs (platform team)
gitops/workloads/   the demo service (application team)
app/                demo service, load generator, tests
tests/              live, policy and alert tests
docs/               runbook, evidence, project selection
```

More: [why this project](docs/why-this-project.md) · [error budget runbook](docs/runbooks/error-budget-burn.md)
