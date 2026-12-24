### Verified Delivery Platform

*GitOps, Kubernetes & Supply Chain Security*

**Problem.** Pipelines check a release once and then trust it. The cluster will run any image it is given, and a clean scan says nothing about whether the release works.

**What I built.** A GitOps platform in which Kubernetes admission rejects any image without a trusted signature and a signed SBOM, and live Prometheus error rates decide whether a release continues.

**Result.** I shipped a signed, scanned but faulty version on purpose. It was aborted in 56 seconds, never ran on more than 1 of 4 pods, and the previous version kept serving. 18 live tests attack the running cluster to prove each control.

**Stack.** Terraform · Kubernetes · Argo CD · Argo Rollouts · Kyverno · Cosign · Trivy · Prometheus · Grafana · GitHub Actions · Python

[Code and architecture](https://github.com/maor9090/devops-gitops-platform)
