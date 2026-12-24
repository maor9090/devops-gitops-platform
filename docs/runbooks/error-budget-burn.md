# Runbook: demo-api error budget burn

| Alert | Meaning | Response |
| --- | --- | --- |
| `DemoApiErrorBudgetFastBurn` | Over 7.2% errors across both 1h and 5m | Act now |
| `DemoApiErrorBudgetSlowBurn` | Over 3% errors across both 6h and 30m | Same working day |
| `DemoApiNoTraffic` | No metrics for 5 minutes, so the SLO is blind | Same working day |

## 1. Is a release in progress?

```bash
./platform.sh status
```

- **Rollout is `Degraded`:** the gate already aborted it and the old version is serving. Go to step 3.
- **Rollout is `Progressing`:** the gate decides within about 80 seconds per step. Watch it.
- **Rollout is `Healthy`:** the problem is in a version that passed the gate, or outside the release. Go to step 2.

## 2. Which version is failing?

Open <http://localhost:13000/d/release-health> and read "Error ratio by version".

- **Only the newest version:** go to step 3.
- **All versions:** a dependency or the platform is the likely cause. A rollback will not help.
- **No data:** check that Prometheus can still scrape port 9102 (`api-ingress` network policy, PodMonitor).

## 3. Roll back

```bash
./platform.sh rollback
```

This reverts the last release commit. Do not use `kubectl argo rollouts undo`: Argo CD would put the version in Git straight back.

## 4. Confirm

- `./platform.sh status` shows the Rollout as `Healthy`.
- The 5m burn rate on the dashboard falls below 1x within about 5 minutes.

## 5. Afterwards

If a release passed the gate and still caused this alert, the gate missed it. Find out whether the canary had too little traffic, or whether the failure is one that the error ratio and p95 latency do not show.
