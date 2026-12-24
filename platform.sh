#!/usr/bin/env bash
# Entry point for the platform. Run `./platform.sh help` for usage.
# On the host this script only starts the toolbox container, which then runs the
# same script with every tool available. Host requirements: Docker and bash.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

usage() {
  cat <<'EOF'
Usage: ./platform.sh COMMAND

  up                              Create everything and deploy demo-api 1.0.0
  release X.Y.Z [--fault-rate R]  Build, scan, sign and promote a version
  rollback                        Revert the last release commit
  verify                          Run the live security and delivery tests
  sync                            Push local gitops/ changes to the deployment repo
  status                          Show applications, rollout and URLs
  argocd-password                 Print the Argo CD admin password
  lint                            Run every static check that CI runs
  shell                           Open a shell in the toolbox
  down                            Destroy everything except keys/ and .env
EOF
}

# --- Host side ----------------------------------------------------------------

run_in_toolbox() {
  docker info >/dev/null 2>&1 || { echo "error: Docker is not running" >&2; exit 1; }
  local mount="$ROOT" tty=() status=0
  if command -v cygpath >/dev/null; then mount="$(cygpath -m "$ROOT")"; fi
  if [ -t 0 ] && [ -t 1 ]; then tty=(-it); fi
  # Stops Git Bash from rewriting container paths.
  export MSYS_NO_PATHCONV=1

  docker build -q -t vdp-toolbox toolbox >/dev/null
  # A dedicated network keeps this project off kind's shared default network.
  docker network inspect vdp >/dev/null 2>&1 || docker network create vdp >/dev/null
  docker run --rm ${tty[@]+"${tty[@]}"} --network vdp \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -v "$mount:/work" -v vdp-toolbox-cache:/cache \
    -e "HOST_UID=$(id -u)" -e "HOST_GID=$(id -g)" -e "HOST_OS=$(uname -s)" \
    vdp-toolbox "$@" || status=$?
  if [ "$1" = down ] && [ "$status" = 0 ]; then
    docker network rm vdp >/dev/null
    docker volume rm vdp-toolbox-cache >/dev/null
    docker image rm vdp-toolbox >/dev/null
  fi
  return "$status"
}

if [ -z "${IN_TOOLBOX:-}" ]; then
  case "${1:-help}" in
    up | release | rollback | verify | sync | status | argocd-password | lint | shell | down) run_in_toolbox "$@" ;;
    *) usage ;;
  esac
  exit
fi

# --- Toolbox side -------------------------------------------------------------

WORK="$ROOT/.work"
DEPLOY="$WORK/delivery"
IMAGE_FILE="gitops/workloads/demo/kustomization.yaml"
REPO="registry.local:5000/demo-api"
GIT_URL="http://git.local:3000/platform/delivery.git"
mkdir -p "$WORK"
export KUBECONFIG="$WORK/kubeconfig"
# Adds the registry's private CA, written by Terraform, to the public roots.
export SSL_CERT_DIR="/etc/ssl/certs:$WORK/ca"

# On Linux the container writes as root, so hand the files back to the caller.
restore_owner() {
  if [ "${HOST_OS:-}" = Linux ]; then
    chown -R "$HOST_UID:$HOST_GID" .work keys .env kubeconfig infra/terraform 2>/dev/null || true
  fi
}
trap restore_owner EXIT

say() { printf '\n==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

load_env() {
  [ -f .env ] || cp .env.example .env
  while grep -q '=CHANGE_ME$' .env; do
    # Replace one at a time so every password is different.
    awk -v pw="$(openssl rand -hex 16)" '!done && /=CHANGE_ME$/ {sub(/CHANGE_ME$/, pw); done=1} {print}' .env >"$WORK/env"
    cat "$WORK/env" >.env && rm "$WORK/env"
  done
  set -a
  # shellcheck disable=SC1091
  . ./.env
  set +a
}

# The kubeconfig on disk is for the host. The toolbox reaches the API server by name.
load_kubeconfig() {
  [ -f kubeconfig ] || die "no cluster yet, run ./platform.sh up"
  sed -E 's#server: .*#server: https://vdp-control-plane:6443#' kubeconfig >"$KUBECONFIG"
  chmod 600 "$KUBECONFIG"
}

ensure_keys() {
  mkdir -p keys
  if [ ! -f keys/cosign.key ]; then
    say "Generating signing key pair in keys/ (gitignored)"
    cosign generate-key-pair --output-key-prefix keys/cosign
  fi
  # No transparency log: a local demo must not publish to the public Rekor.
  [ -f "$WORK/signing-config.json" ] || cosign signing-config create \
    --no-default-fulcio --no-default-oidc --no-default-rekor --no-default-tsa \
    --out "$WORK/signing-config.json"
}

tf() {
  export KIND_EXPERIMENTAL_DOCKER_NETWORK=vdp
  export TF_VAR_kubeconfig_path="$ROOT/kubeconfig"
  export TF_VAR_ca_path="$WORK/ca/registry-ca.crt"
  export TF_VAR_grafana_admin_password="$GRAFANA_ADMIN_PASSWORD"
  export TF_VAR_ports="{argocd=$ARGOCD_PORT,grafana=$GRAFANA_PORT,gitea=$GITEA_PORT,registry=$REGISTRY_PORT}"
  TF_VAR_cosign_public_key="$(cat keys/cosign.pub)"
  export TF_VAR_cosign_public_key
  terraform -chdir=infra/terraform "$@"
}

# The full plan output goes to a log file, the terminal gets one line per resource.
tf_quiet() {
  if ! tf "$@" -no-color >"$WORK/terraform.log" 2>&1; then
    tail -n 40 "$WORK/terraform.log" >&2
    die "terraform failed, full log in .work/terraform.log"
  fi
  grep -E '(Creation|Destruction|Modifications) complete|complete!' "$WORK/terraform.log" | sed 's/ \[id=.*//'
}

# --- Deployment repo ----------------------------------------------------------

# Credentials go in a header, so they never land in a URL or in .git/config.
dgit() {
  local auth
  auth="$(printf 'platform:%s' "$GITEA_ADMIN_PASSWORD" | base64 | tr -d '\n')"
  GIT_TERMINAL_PROMPT=0 git -C "$DEPLOY" \
    -c "http.extraHeader=Authorization: Basic $auth" \
    -c user.name=platform-bot -c user.email=platform-bot@example.invalid "$@"
}

ensure_repo() {
  local i
  for i in $(seq 60); do
    curl -fsS http://git.local:3000/api/healthz >/dev/null 2>&1 && break
    [ "$i" = 60 ] && die "Gitea did not become ready"
    sleep 2
  done
  if ! grep -qw platform <<<"$(docker exec vdp-gitea gitea admin user list)"; then
    docker exec vdp-gitea gitea admin user create --admin --username platform \
      --password "$GITEA_ADMIN_PASSWORD" --email platform@example.invalid --must-change-password=false >/dev/null
  fi
  curl -fsS "$GIT_URL/info/refs?service=git-upload-pack" -o /dev/null 2>/dev/null ||
    curl -fsS -u "platform:$GITEA_ADMIN_PASSWORD" -H 'Content-Type: application/json' \
      -d '{"name":"delivery","default_branch":"main"}' \
      http://git.local:3000/api/v1/user/repos -o /dev/null
  if [ ! -d "$DEPLOY/.git" ]; then
    mkdir -p "$DEPLOY"
    dgit init -q -b main
    dgit remote add origin "$GIT_URL"
  fi
  dgit fetch -q origin
  if dgit rev-parse -q --verify origin/main >/dev/null; then dgit checkout -q -f -B main origin/main; fi
}

current_digest() { grep -oE 'sha256:[0-9a-f]{64}' "$DEPLOY/$IMAGE_FILE" 2>/dev/null || true; }

set_digest() { sed -i -E "s/sha256:[0-9a-f]{64}/$1/" "$DEPLOY/$IMAGE_FILE"; }

# Copies gitops/ into the deployment repo and keeps the digest already deployed.
copy_manifests() {
  local digest
  digest="$(current_digest)"
  rm -rf "$DEPLOY/gitops"
  cp -R gitops "$DEPLOY/gitops"
  if [ -n "$digest" ]; then set_digest "$digest"; fi
}

refresh_apps() {
  # Skips the polling delay. Argo CD would pick the commit up by itself anyway.
  kubectl -n argocd annotate application --all argocd.argoproj.io/refresh=normal --overwrite >/dev/null
}

push_deploy() {
  dgit add -A
  if dgit diff --cached --quiet; then
    echo "deployment repo already up to date"
  else
    dgit commit -q -m "$1"
    dgit push -q origin main
    echo "pushed: $1"
  fi
  refresh_apps
}

# --- Build and sign -----------------------------------------------------------

# build TAG [docker build args...]: pushes one image and prints its digest. The
# Docker daemon pushes through the published port, everything else uses $REPO.
build() {
  local tag="$1"
  shift
  docker buildx build -q --push --provenance=false --sbom=false \
    --metadata-file "$WORK/build-meta.json" -t "localhost:$REGISTRY_PORT/demo-api:$tag" "$@" app >/dev/null
  grep -o '"containerimage.digest": *"sha256:[0-9a-f]*"' "$WORK/build-meta.json" | grep -oE 'sha256:[0-9a-f]{64}'
}

sign() { # sign DIGEST [KEY]
  cosign sign -y --key "${2:-keys/cosign.key}" --signing-config "$WORK/signing-config.json" "$REPO@$1"
}

attest_sbom() { # attest_sbom DIGEST [KEY]
  trivy image -q --image-src remote --format cyclonedx --output "$WORK/sbom.json" "$REPO@$1"
  cosign attest -y --key "${2:-keys/cosign.key}" --signing-config "$WORK/signing-config.json" \
    --type cyclonedx --predicate "$WORK/sbom.json" "$REPO@$1"
}

build_release() { # build_release VERSION FAULT_RATE -> sets DIGEST
  say "Test and build $1"
  docker buildx build -q --target test app >/dev/null
  DIGEST="$(build "$1" --build-arg "APP_VERSION=$1" --build-arg "FAULT_RATE=$2")"
  echo "$DIGEST"
  say "Scan: fail on fixable HIGH or CRITICAL findings"
  trivy image -q --image-src remote --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed \
    --exit-code 1 "$REPO@$DIGEST"
  say "Sign image and attest SBOM"
  sign "$DIGEST"
  attest_sbom "$DIGEST"
}

# --- Commands -----------------------------------------------------------------

wait_app() { # wait_app NAME TIMEOUT_SECONDS
  local deadline=$((SECONDS + $2)) state=
  while [ $SECONDS -lt $deadline ]; do
    state="$(kubectl -n argocd get application "$1" -o jsonpath='{.status.sync.status}/{.status.health.status}' 2>/dev/null || true)"
    if [ "$state" = Synced/Healthy ]; then echo "$1: $state"; return 0; fi
    sleep 5
  done
  kubectl -n argocd get applications || true
  kubectl -n argocd get application "$1" -o jsonpath='{.status.health.message}{"\n"}{.status.operationState.message}{"\n"}' || true
  die "$1 did not become healthy (last state: ${state:-missing})"
}

cmd_up() {
  load_env
  ensure_keys
  say "Terraform: registry, git server, cluster, trust root, Argo CD"
  tf init -input=false >/dev/null
  tf_quiet apply -input=false -auto-approve -compact-warnings
  load_kubeconfig
  ensure_repo
  if [ -z "$(current_digest)" ]; then
    build_release 1.0.0 0
    copy_manifests
    set_digest "$DIGEST"
  else
    copy_manifests
  fi
  say "Hand over to GitOps"
  push_deploy "platform: sync manifests"
  local app
  for app in kyverno monitoring argo-rollouts guardrails demo root; do wait_app "$app" 900; done
  cmd_status
}

cmd_sync() {
  load_env
  load_kubeconfig
  ensure_repo
  copy_manifests
  push_deploy "platform: sync manifests"
}

cmd_release() {
  local version="${1:-}" fault=0
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "usage: release X.Y.Z [--fault-rate 0..1]"
  if [ "${2:-}" = --fault-rate ]; then fault="${3:?missing value}"; fi
  load_env
  load_kubeconfig
  ensure_keys
  ensure_repo
  build_release "$version" "$fault"
  say "Promote by digest"
  set_digest "$DIGEST"
  push_deploy "release: demo-api $version"
}

cmd_rollback() {
  load_env
  load_kubeconfig
  ensure_repo
  [[ "$(dgit log -1 --format=%s)" == release:* ]] || die "the last deployment commit is not a release"
  dgit revert --no-edit HEAD >/dev/null
  dgit push -q origin main
  refresh_apps
  dgit log -1 --format='pushed: %s'
}

cmd_status() {
  load_env
  load_kubeconfig
  say "Applications"
  kubectl -n argocd get applications
  say "Rollout"
  kubectl -n demo get rollout,analysisrun,pods
  say "Endpoints"
  echo "Argo CD  http://localhost:$ARGOCD_PORT  admin / \$(./platform.sh argocd-password)"
  echo "Grafana  http://localhost:$GRAFANA_PORT/d/release-health  admin / GRAFANA_ADMIN_PASSWORD in .env"
  echo "Gitea    http://localhost:$GITEA_PORT/platform/delivery  platform / GITEA_ADMIN_PASSWORD in .env"
}

cmd_argocd_password() {
  load_kubeconfig
  kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
  echo
}

cmd_verify() {
  load_env
  load_kubeconfig
  ensure_keys
  ensure_repo
  # shellcheck source=tests/live.sh
  . tests/live.sh
  run_live_tests
}

cmd_lint() {
  say "Unit tests"
  docker buildx build -q --target test app >/dev/null
  echo "unit tests ok"
  say "Shell and workflow lint"
  shellcheck -x platform.sh toolbox/install-tools.sh tests/live.sh
  echo "shellcheck ok"
  actionlint
  echo "actionlint ok"
  say "Terraform"
  terraform -chdir=infra/terraform fmt -check -recursive
  TF_DATA_DIR=/cache/terraform-lint terraform -chdir=infra/terraform init -backend=false -input=false >/dev/null
  TF_DATA_DIR=/cache/terraform-lint terraform -chdir=infra/terraform validate
  say "Manifests"
  local schemas='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
  helm template root gitops/root >"$WORK/root.yaml"
  helm template root-app infra/terraform/charts/root-app >"$WORK/root-app.yaml"
  kubectl kustomize gitops/guardrails >"$WORK/guardrails.yaml"
  kubectl kustomize gitops/workloads/demo >"$WORK/demo.yaml"
  # The policy kinds are skipped here and covered by the policy tests below.
  kubeconform -strict -summary -kubernetes-version 1.36.0 -schema-location default -schema-location "$schemas" \
    -skip ImageValidatingPolicy,ValidatingPolicy \
    "$WORK/root.yaml" "$WORK/root-app.yaml" "$WORK/guardrails.yaml" "$WORK/demo.yaml"
  say "Policy tests"
  kyverno test tests/policies
  say "Alert rule tests"
  # promtool wants the bare rule groups, not the PrometheusRule wrapper.
  awk '/^spec:/{f=1;next} f{sub(/^  /,""); print}' gitops/guardrails/slo-rules.yaml >"$WORK/slo-rules.yaml"
  promtool test rules tests/alerts/slo_test.yaml
  say "Misconfiguration and secret scan"
  # tests/policies holds manifests that are bad on purpose.
  trivy config -q --severity HIGH,CRITICAL --exit-code 1 --ignorefile .trivyignore.yaml \
    --skip-dirs .work --skip-dirs tests/policies .
  gitleaks git . --no-banner
}

cmd_shell() {
  load_env
  if [ -f kubeconfig ]; then load_kubeconfig; fi
  bash
}

cmd_down() {
  load_env
  ensure_keys
  tf init -input=false >/dev/null
  # Deleting the cluster removes everything in it. Uninstalling the releases one by
  # one first is slow, and hangs when an admission webhook is unhealthy.
  local inside
  inside="$(tf state list 2>/dev/null | grep -E '^(helm_release|kubernetes_)' || true)"
  # shellcheck disable=SC2086
  if [ -n "$inside" ]; then tf state rm $inside >/dev/null; fi
  tf_quiet destroy -input=false -auto-approve -compact-warnings
  local images
  images="$(docker image ls -q --filter "reference=localhost:$REGISTRY_PORT/demo-api" | sort -u)"
  # shellcheck disable=SC2086
  if [ -n "$images" ]; then docker image rm -f $images >/dev/null; fi
  rm -rf "$WORK" kubeconfig
  echo "Removed the cluster, containers, volumes and built images. keys/ and .env are kept."
}

command="${1:-help}"
shift || true
case "$command" in
  argocd-password) cmd_argocd_password ;;
  up | release | rollback | verify | sync | status | lint | shell | down) "cmd_$command" "$@" ;;
  *) usage ;;
esac
