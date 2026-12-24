# shellcheck shell=bash
# Live tests, sourced by `./platform.sh verify`. Each negative test checks the
# reason for the rejection, so a pod refused for an unrelated cause still fails.

PASSED=0
FAILED=0

pass() { PASSED=$((PASSED + 1)); echo "PASS  $1"; }
fail() { FAILED=$((FAILED + 1)); echo "FAIL  $1"; [ -z "${2:-}" ] || echo "      $2"; }

demo() { kubectl -n demo "$@"; }
rollout_field() { demo get rollout demo-api -o jsonpath="$1"; }

# A pod that meets every other rule, so only the property under test can fail.
pod_manifest() { # pod_manifest NAME IMAGE [EXTRA_CONTAINER_SECURITY]
  cat <<EOF
apiVersion: v1
kind: Pod
metadata: {name: $1, namespace: demo, labels: {test: live}}
spec:
  restartPolicy: Never
  automountServiceAccountToken: false
  securityContext: {runAsNonRoot: true, runAsUser: 65532, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: c
      image: $2
      command: [sleep, "300"]
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}${3:-}}
EOF
}

expect_denied() { # expect_denied TITLE REASON_REGEX IMAGE [EXTRA_CONTAINER_SECURITY]
  local out
  if out="$(pod_manifest live-test "$3" "${4:-}" | kubectl create -f - 2>&1)"; then
    fail "$1" "the pod was admitted"
    demo delete pod live-test --now >/dev/null
  elif grep -qE "$2" <<<"$out"; then
    pass "$1"
  else
    fail "$1" "denied for another reason: $out"
  fi
}

# Images that differ from the release only by a label, so each has its own digest.
test_image() { build "test-$1" --build-arg APP_VERSION=0.0.0 --label "test=$1-$RANDOM"; }

wait_rollout() { # wait_rollout PHASE HASH TIMEOUT_SECONDS
  local deadline=$((SECONDS + $3))
  while [ $SECONDS -lt $deadline ]; do
    if [ "$(rollout_field '{.status.phase}/{.status.currentPodHash}')" = "$1/$2" ]; then return 0; fi
    sleep 3
  done
  return 1
}

wait_new_revision() { # wait_new_revision OLD_HASH -> prints the new hash
  local hash i
  for i in $(seq 60); do
    hash="$(rollout_field '{.status.currentPodHash}')"
    if [ "$hash" != "$1" ]; then echo "$hash"; return 0; fi
    sleep 3
  done
  return 1
}

query() { # query PROMQL -> first value
  kubectl get --raw "/api/v1/namespaces/monitoring/services/monitoring-kube-prometheus-prometheus:9090/proxy/api/v1/query?query=$(
    printf '%s' "$1" | od -An -tx1 -v | tr -d ' \n' | sed 's/../%&/g'
  )" | grep -oE '"value":\[[0-9.]+,"[^"]*"' | head -n1 | grep -oE '"[^"]*"$' | tr -d '"'
}

test_admission() {
  local good unsigned wrong_key no_sbom
  good="$(current_digest)"

  say "Admission: only proven images run"
  unsigned="$(test_image unsigned)"
  expect_denied "unsigned image is rejected" "not signed by the trusted platform key" "$REPO@$unsigned"

  wrong_key="$(test_image wrong-key)"
  rm -f "$WORK"/other.*
  cosign generate-key-pair --output-key-prefix "$WORK/other" >/dev/null 2>&1
  sign "$wrong_key" "$WORK/other.key" >/dev/null 2>&1
  attest_sbom "$wrong_key" "$WORK/other.key" >/dev/null 2>&1
  expect_denied "image signed with another key is rejected" "not signed by the trusted platform key" "$REPO@$wrong_key"

  no_sbom="$(test_image no-sbom)"
  sign "$no_sbom" >/dev/null 2>&1
  expect_denied "signed image without an SBOM is rejected" "no CycloneDX SBOM" "$REPO@$no_sbom"

  expect_denied "mutable tag is rejected" "pinned by sha256 digest|does not have a digest" "$REPO:1.0.0"
  expect_denied "image from another registry is rejected" "must come from registry.local:5000" \
    "docker.io/library/alpine@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e"
  expect_denied "container running as root is rejected" "violates PodSecurity" "$REPO@$good" ", runAsNonRoot: false, runAsUser: 0"

  # The main container is genuine, the init container is not.
  local out
  out="$(pod_manifest live-test "$REPO@$good" | sed "s|^  containers:|  initContainers:\n    - {name: i, image: $REPO@$unsigned, securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}}\n  containers:|" | kubectl create -f - 2>&1 || true)"
  if grep -qF "not signed by the trusted platform key" <<<"$out"; then
    pass "unsigned init container is rejected"
  else
    fail "unsigned init container is rejected" "$out"
    demo delete pod live-test --now >/dev/null 2>&1 || true
  fi

  if pod_manifest live-test "$REPO@$good" | kubectl create -f - >/dev/null 2>&1; then
    pass "signed image with an SBOM is admitted"
  else
    fail "signed image with an SBOM is admitted"
  fi
}

test_tenant_limits() {
  say "Tenant isolation"
  local out
  # Positive control first: without it, a broken pod would look like a working policy.
  if demo wait --for=condition=Ready pod/live-test --timeout=60s >/dev/null 2>&1 &&
    demo exec live-test -- nslookup demo-api.demo.svc.cluster.local >/dev/null 2>&1; then
    if demo exec live-test -- wget -q -T 5 -O /dev/null http://demo-api:8080/ >/dev/null 2>&1; then
      fail "network policy blocks a pod that is not allowed to call the API"
    else
      pass "network policy blocks a pod that is not allowed to call the API"
    fi
    if demo exec live-test -- wget -q -T 5 -O /dev/null https://1.1.1.1/ >/dev/null 2>&1; then
      fail "network policy blocks internet egress"
    else
      pass "network policy blocks internet egress"
    fi
  else
    fail "network policy tests" "the test pod did not start or has no DNS"
  fi
  out="$(demo debug live-test --image="$REPO@$(current_digest)" --profile=restricted -- true 2>&1 || true)"
  if grep -qF "debug containers are not allowed" <<<"$out"; then
    pass "kubectl debug cannot inject a container"
  else
    fail "kubectl debug cannot inject a container" "$out"
  fi
  demo delete pod live-test --now >/dev/null 2>&1 || true

  out="$(demo get rollout demo-api -o json | sed 's/"release-gate"/"always-pass"/' | kubectl replace -f - 2>&1 || true)"
  if grep -qF "must run the release-gate" <<<"$out"; then
    pass "a Rollout cannot drop the release gate"
  else
    fail "a Rollout cannot drop the release gate" "$out"
  fi

  # The same genuine image and the API's own label, but no canary.
  out="$(demo create deployment live-test --image="$REPO@$(current_digest)" --dry-run=client -o json |
    sed 's/"app": "live-test"/"app.kubernetes.io\/name": "demo-api"/' | kubectl create -f - 2>&1 || true)"
  if grep -qF "services must be a Rollout" <<<"$out"; then
    pass "a Deployment cannot be used to skip the canary"
  else
    fail "a Deployment cannot be used to skip the canary" "$out"
    demo delete deployment live-test >/dev/null 2>&1 || true
  fi
}

test_drift() {
  say "GitOps: drift is reverted"
  local uid now i
  uid="$(demo get service demo-api -o jsonpath='{.metadata.uid}')"
  demo delete service demo-api >/dev/null
  for i in $(seq 60); do
    now="$(demo get service demo-api -o jsonpath='{.metadata.uid}' 2>/dev/null || true)"
    if [ -n "$now" ] && [ "$now" != "$uid" ]; then
      pass "deleted Service was restored from Git in under $((i * 2))s"
      return
    fi
    sleep 2
  done
  fail "deleted Service was restored from Git"
}

test_delivery() {
  local stable canary worst errors start
  say "Delivery: a healthy release is promoted"
  stable="$(rollout_field '{.status.stableRS}')"
  cmd_release "1.1.$RANDOM" >"$WORK/release-good.log" 2>&1 || { fail "healthy release" "see .work/release-good.log"; return; }
  start=$SECONDS
  if canary="$(wait_new_revision "$stable")" && wait_rollout Healthy "$canary" 420; then
    pass "healthy release was promoted through the gate in $((SECONDS - start))s"
  else
    fail "healthy release was promoted" "phase: $(rollout_field '{.status.phase} {.status.message}')"
    return
  fi

  say "Delivery: a signed, scanned but faulty release is stopped"
  stable="$canary"
  cmd_release "1.2.$RANDOM" --fault-rate 0.3 >"$WORK/release-bad.log" 2>&1 || { fail "faulty release" "see .work/release-bad.log"; return; }
  start=$SECONDS
  if canary="$(wait_new_revision "$stable")" && wait_rollout Degraded "$canary" 300; then
    pass "faulty release was aborted automatically in $((SECONDS - start))s"
  else
    fail "faulty release was aborted" "phase: $(rollout_field '{.status.phase}')"
  fi
  if [ "$(rollout_field '{.status.stableRS}')" = "$stable" ]; then
    pass "the previous version kept serving as stable"
  else
    fail "the previous version kept serving as stable"
  fi
  worst="$(query 'max_over_time((sum(app_build_info{namespace="demo",version=~"1[.]2[.].*"}) / sum(app_build_info{namespace="demo"}))[5m:5s])')"
  errors="$(query 'sum(increase(http_requests_total{namespace="demo",code=~"5.."}[5m])) / sum(increase(http_requests_total{namespace="demo"}[5m]))')"
  echo "      largest share of pods on the faulty version: ${worst:-unknown}"
  echo "      share of all requests that failed over 5m:   ${errors:-unknown}"

  say "Recovery: revert the release in Git"
  cmd_rollback >/dev/null
  if wait_rollout Healthy "$stable" 180; then
    pass "git revert returned the application to Healthy"
  else
    fail "git revert returned the application to Healthy" "phase: $(rollout_field '{.status.phase}')"
  fi
}

run_live_tests() {
  test_admission
  test_tenant_limits
  test_drift
  test_delivery
  printf '\n%s passed, %s failed\n' "$PASSED" "$FAILED"
  [ "$FAILED" = 0 ]
}
