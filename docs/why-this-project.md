# Why this project

Research date: 24 December 2026. The question was which single project shows the most of what DevOps, platform and security-adjacent roles ask for.

## What postings ask for

| Signal | Figure | Source |
| --- | --- | --- |
| Kubernetes in DevOps Engineer postings | 67% of 3,116 | [Katori](https://katori.ai/skills-for/devops-engineer) |
| Terraform in DevOps Engineer postings | 64% of 3,116 | [Katori](https://katori.ai/skills-for/devops-engineer) |
| Kubernetes / CI/CD / Terraform in Platform Engineer postings | 61% / 58% / 56% of 2,638 | [Skillenai](https://skillenai.com/data/role/platform-engineer) |
| GitOps in DevOps / SRE / Platform roles at tech companies | 17% / 16% / 14% | [Jobpedia](https://jobpedia.ai/skills/gitops) |
| GitOps roles that also require Kubernetes / Terraform | 85% / 68% of 392 | [Jobpedia](https://jobpedia.ai/skills/gitops) |
| Security Engineer share of DevOps-market postings | 16% of 12,774 | [DevOps Projects HQ](https://devopsprojectshq.com/role/devops-market-h2-2026/) |
| Container users running Kubernetes in production | 82% | [CNCF survey](https://www.cncf.io/announcements/2026/01/20/kubernetes-established-as-the-de-facto-operating-system-for-ai-as-production-use-hits-82-in-2025-cncf-annual-cloud-native-survey/) |

The samples and methods differ, so compare figures within a row and not between rows. Most of the data is weighted towards the US or has no country filter.

Tel Aviv postings read for this project repeat one combination: Argo CD, Terraform, Prometheus and **safe delivery** (canary analysis, automated gates, fast rollback). Examples: [Gotfriends](https://jobify360.co.il/jobs/4464286063-in), [AllJobs 8939958](https://www.alljobs.co.il/Search/UploadSingle.aspx?JobID=8939958), [Play Perfect](https://www.jobstore.com/il/job/l42886639/devops-engineer-job). This is a handful of postings, not a statistical sample.

Supply chain security is the differentiator. DevSecOps roles name signing, SBOMs and admission control directly ([example](https://job-boards.greenhouse.io/neweratech/jobs/8951939002)), and EU Cyber Resilience Act reporting duties started on 11 September 2026.

## Options considered

| Project | Why not |
| --- | --- |
| Cloud landing zone in Terraform | Strong on IaC, but costs money to keep running and shows little about operations |
| Internal developer portal (Backstage) | On trend, but mostly front-end and catalogue work |
| Observability stack | Common in portfolios, and hard to tell apart from an installed Helm chart |
| Plain Argo CD deployment | Expected, no longer distinctive |
| **Verified delivery platform** | **Chosen.** Uses the most requested tools together, and its claims can be tested live in an interview |
