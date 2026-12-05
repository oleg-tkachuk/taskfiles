#!/usr/bin/env bash
# k8s: names and the context reach kubectl and helm as data, never as shell.
source "$(dirname "$0")/lib.sh"

# The deployment exists unless FAKE_NO_DEPLOY is set; its selector is app=web.
# FAKE_UNREACHABLE takes the API server away; FAKE_FORBIDDEN answers a lookup
# with an error other than "not found", as RBAC or an expired login does.
shim kubectl '
case "$*" in
  *" version "*) [ -z "${FAKE_UNREACHABLE:-}" ] ;;
  *"config get-contexts -o name"*) printf "dev\nprod\n" ;;
  *"config current-context"*) printf "dev\n" ;;
  *"-o go-template="*) [ -n "${FAKE_NO_LABELS:-}" ] || printf "app=web," ;;
  *" get deploy/"*"--ignore-not-found"*)
    if [ -n "${FAKE_FORBIDDEN:-}" ]; then echo "Error from server (Forbidden)" >&2; exit 1; fi
    [ -n "${FAKE_NO_DEPLOY:-}" ] || echo deployment.apps/web ;;
  *" get deploy/"*) [ -z "${FAKE_NO_DEPLOY:-}" ] ;;
  *) exit 0 ;;
esac'
shim helm 'exit 0'

# A value that runs a command if any shell ever parses it.
INJECT="\$(touch $WORK/pwned)"

expect_not_pwned() {
  if [ -e "$WORK/pwned" ]; then fail "$1: a command substitution ran"; rm -f "$WORK/pwned"; else pass "$1"; fi
}

# ─── happy paths ─────────────────────────────────────────────────────────────
consumer k8s k8s '{ PROJECT_NAME: web, K8S_NAMESPACE: apps, K8S_CONTEXT: dev }'

run_task k8s:restart
expect_status ok "restart: rolls an existing deployment"
expect_call "kubectl --context dev -n apps rollout restart deploy/web" "restart: rolls deploy/web in apps on dev"
expect_call "kubectl --context dev -n apps rollout status deploy/web --timeout=2m" "restart: waits with the default timeout"
expect_output "rolled web" "restart: reports the roll"

reset_calls
export FAKE_NO_DEPLOY=1
run_task k8s:restart
expect_status ok "restart: an absent deployment is skipped, not failed"
refute_call "rollout restart" "restart: nothing is rolled when the deployment is absent"
expect_output "deploy/web not found in apps" "restart: says why it skipped"
unset FAKE_NO_DEPLOY

# No cluster at all is a skip too — this task sits in chains that stay green
# on a laptop with nothing running — but it says that, not "not found".
reset_calls
export FAKE_UNREACHABLE=1
run_task k8s:restart
expect_status ok "restart: an unreachable cluster is skipped, not failed"
refute_call "rollout restart" "restart: nothing is rolled when the cluster is unreachable"
expect_output "cluster unreachable" "restart: says the cluster was unreachable"
refute_output "not found" "restart: an unreachable cluster is not reported as an absent deployment"

# In a chain that deploys, a cluster that did not answer is a roll that never
# ran: RESTART_UNREACHABLE=fail makes it one.
reset_calls
run_task k8s:restart RESTART_UNREACHABLE=fail
expect_status fail "restart: RESTART_UNREACHABLE=fail fails on an unreachable cluster"
expect_output "✖ fail  · web · k8s · cluster unreachable — nothing was rolled" "restart: and says nothing was rolled"
refute_output "skipping" "restart: and does not report a skip"
refute_call "rollout restart" "restart: nothing is rolled then either"

run_task k8s:restart RESTART_UNREACHABLE=skip
expect_status ok "restart: RESTART_UNREACHABLE=skip is the default spelled out"
run_task k8s:restart RESTART_UNREACHABLE=
expect_status ok "restart: an empty RESTART_UNREACHABLE is the default"
unset FAKE_UNREACHABLE

# It is about the cluster alone: one that answers is rolled, and an absent
# deployment is still nothing to roll.
reset_calls
run_task k8s:restart RESTART_UNREACHABLE=fail
expect_status ok "restart: RESTART_UNREACHABLE=fail rolls on a cluster that answers"
expect_call "rollout restart deploy/web" "restart: the deployment is rolled under it"
export FAKE_NO_DEPLOY=1
run_task k8s:restart RESTART_UNREACHABLE=fail
expect_status ok "restart: RESTART_UNREACHABLE=fail still skips an absent deployment"
expect_output "deploy/web not found in apps" "restart: and says that is why"
unset FAKE_NO_DEPLOY

reset_calls
run_task k8s:restart RESTART_UNREACHABLE=yes
expect_status fail "restart: RESTART_UNREACHABLE takes skip or fail and nothing else"
expect_output "RESTART_UNREACHABLE is yes" "restart: the refusal names the value"
refute_call "kubectl" "restart: nothing runs on another value"

# A cluster that answers with anything but "not found" is a failure: the old
# pods would keep running behind a green step.
reset_calls
export FAKE_FORBIDDEN=1
run_task k8s:restart
expect_status fail "restart: a lookup the cluster refused fails"
refute_call "rollout restart" "restart: nothing is rolled when the lookup failed"
expect_output "could not look up deploy/web in apps" "restart: says the lookup failed"
unset FAKE_FORBIDDEN

reset_calls
run_task k8s:status
expect_status ok "status: shows the deployment and its pods"
expect_call "kubectl --context dev -n apps get deploy/web -o wide" "status: gets the deployment"
expect_call "kubectl --context dev -n apps get pods -l app=web -o wide" "status: lists pods by the deployment's own selector"

reset_calls
run_task k8s:upgrade VALUES=values.yaml
expect_status ok "upgrade: installs the chart"
expect_call "helm upgrade --install web ./deploy/chart --namespace apps --create-namespace --kube-context dev --values values.yaml" "upgrade: passes release, chart, namespace, context and values"

# ─── injection ───────────────────────────────────────────────────────────────
consumer k8s k8s "{ PROJECT_NAME: 'web$INJECT', K8S_NAMESPACE: 'ns$INJECT', K8S_CONTEXT: 'ctx$INJECT' }"

reset_calls
run_task k8s:restart
expect_status ok "restart: hostile names still run"
expect_not_pwned "restart: names and context are not run as shell"
expect_call "kubectl --context ctx$INJECT -n ns$INJECT rollout restart deploy/web$INJECT" "restart: hostile values reach kubectl verbatim"

reset_calls
run_task k8s:status
expect_not_pwned "status: names and context are not run as shell"
expect_call "kubectl --context ctx$INJECT -n ns$INJECT get deploy/web$INJECT -o wide" "status: hostile values reach kubectl verbatim"

reset_calls
run_task k8s:upgrade
expect_not_pwned "upgrade: names and context are not run as shell"
expect_call "helm upgrade --install web$INJECT ./deploy/chart --namespace ns$INJECT --create-namespace --kube-context ctx$INJECT" "upgrade: hostile values reach helm verbatim"

reset_calls
run_task k8s:doctor
expect_not_pwned "doctor: names and context are not run as shell"

consumer k8s k8s "{ PROJECT_NAME: web, K8S_DEPLOYMENT_NAME: 'dep$INJECT' }"
reset_calls
run_task k8s:restart
expect_not_pwned "restart: a hostile deployment name is not run as shell"
expect_call "rollout restart deploy/dep$INJECT" "restart: a hostile deployment name reaches kubectl verbatim"

# ─── status: a selector with no matchLabels lists no one else's pods ────────
reset_calls
run_task k8s:status
expect_call "get pods -l app=web -o wide" "status: lists the pods the deployment selects"
reset_calls
FAKE_NO_LABELS=1 run_task k8s:status
expect_status ok "status: a matchExpressions-only selector still reports"
refute_call "get pods" "status: no pod list from an empty selector"
expect_output "selects by matchExpressions only" "status: says why the pods are not listed"

# ─── doctor: a pinned context has to be one the kubeconfig has ──────────────
consumer k8s k8s '{ PROJECT_NAME: web, K8S_CONTEXT: dev }'
run_task k8s:doctor
expect_output "context dev (pinned)" "doctor: a pinned context the kubeconfig has is reported"
refute_output "is not in the kubeconfig" "doctor: a context that is there is not reported missing"
consumer k8s k8s '{ PROJECT_NAME: web, K8S_CONTEXT: de }'
run_task k8s:doctor
expect_status fail "doctor: a pinned context the kubeconfig does not have fails"
expect_output "K8S_CONTEXT de is not in the kubeconfig" "doctor: the missing context is named, a prefix of a real one included"

# No K8S_CONTEXT at all, which is how most components start: doctor runs, and
# says the context is whatever kubectl's current one is.
consumer k8s k8s '{ PROJECT_NAME: web }'
run_task k8s:doctor
expect_status ok "doctor: runs with no K8S_CONTEXT set"
refute_output "invalid value" "doctor: an unset K8S_CONTEXT is not a template error"
expect_output "context dev — not pinned" "doctor: reports the current context as unpinned"

# ─── logs: LOG_TAIL, and the old TAIL refused ───────────────────────────────
consumer k8s k8s '{ PROJECT_NAME: web, K8S_NAMESPACE: apps, K8S_CONTEXT: dev }'
reset_calls
run_task k8s:logs LOG_TAIL=500
expect_status ok "logs: runs with LOG_TAIL"
expect_call "logs deploy/web -f --tail=500" "logs: LOG_TAIL sets the backlog"
reset_calls
run_task k8s:logs TAIL=500
expect_status fail "logs: the old TAIL is refused"
expect_output "TAIL is now LOG_TAIL" "logs: the refusal names the new input"
refute_call "logs deploy/" "logs: nothing runs on the old TAIL"

# ─── on the call ─────────────────────────────────────────────────────────────
# A repository that rolls several Deployments includes the module once and
# names each on the call it makes from a task of its own. What the call gives
# wins over what the include gave, for that call alone.
#
# calling <task> <vars as a flow mapping> [include vars] — a consumer whose
# task `go` calls k8s:<task> with those vars, over an include for web in apps.
readonly WEB_IN_APPS='{ PROJECT_NAME: web, K8S_NAMESPACE: apps, K8S_CONTEXT: dev }'
calling() {
  consumer k8s k8s "${3:-$WEB_IN_APPS}"
  cat >> "$CONSUMER/Taskfile.yaml" <<YAML
tasks:
  go:
    cmds:
      - task: k8s:$1
        vars: $2
YAML
}

calling restart '{ K8S_NAMESPACE: jobs, K8S_DEPLOYMENT_NAME: worker }'
reset_calls
run_task go
expect_status ok "on the call: a restart with its own namespace and Deployment passes"
expect_call "kubectl --context dev -n jobs rollout restart deploy/worker" "on the call: K8S_NAMESPACE and K8S_DEPLOYMENT_NAME are what is rolled"
expect_call "kubectl --context dev -n jobs rollout status deploy/worker" "on the call: and what is waited for"
refute_call "-n apps" "on the call: nothing runs in the include's namespace"
refute_call "deploy/web" "on the call: nothing runs on the include's Deployment"
expect_output "web · k8s · rolled worker" "on the call: the line keeps the include's label and names what was rolled"

calling restart '{ PROJECT_NAME: api }'
reset_calls
run_task go
expect_call "-n apps rollout restart deploy/api" "on the call: PROJECT_NAME names the Deployment too"
expect_output "api · k8s · rolled api" "on the call: and is the label of the line"

calling restart '{ PROJECT_NAME: api }' '{ PROJECT_NAME: web, K8S_DEPLOYMENT_NAME: web-server, K8S_CONTEXT: dev }'
reset_calls
run_task go
expect_call "rollout restart deploy/web-server" "on the call: PROJECT_NAME leaves a Deployment the include named"

calling restart '{ K8S_NAMESPACE: "", K8S_DEPLOYMENT_NAME: "", PROJECT_NAME: "" }'
reset_calls
run_task go
expect_call "-n apps rollout restart deploy/web" "on the call: empty values fall back to the include's"
expect_output "web · k8s · rolled web" "on the call: the label among them"

calling uninstall '{ K8S_NAMESPACE: jobs, K8S_DEPLOYMENT_NAME: worker }'
reset_calls
run_task go
expect_call "helm uninstall worker --namespace jobs" "on the call: uninstall removes the release named"
expect_output "Uninstall worker from jobs" "on the call: and asks about it"

calling upgrade '{ K8S_NAMESPACE: jobs, K8S_DEPLOYMENT_NAME: worker }'
reset_calls
run_task go
expect_call "helm upgrade --install worker ./deploy/chart --namespace jobs" "on the call: upgrade installs the release named"

calling status '{ K8S_NAMESPACE: jobs, K8S_DEPLOYMENT_NAME: worker }'
reset_calls
run_task go
expect_call "-n jobs get deploy/worker -o wide" "on the call: status shows the Deployment named"

calling logs '{ K8S_NAMESPACE: jobs, K8S_DEPLOYMENT_NAME: worker }'
reset_calls
run_task go
expect_call "-n jobs logs deploy/worker" "on the call: logs tails the Deployment named"

calling port-forward '{ K8S_NAMESPACE: jobs, K8S_DEPLOYMENT_NAME: worker }'
reset_calls
run_task go
expect_call "-n jobs port-forward deploy/worker 8080:8080" "on the call: port-forward reaches the Deployment named"

# PORT and TARGET_PORT, the names these inputs had, held by the consumer for
# its own use — the port its service listens on, say: Task reads a Taskfile's
# vars ahead of the command line's, and the ports forwarded were then those.
printf 'vars:\n  PORT: 9090\n  TARGET_PORT: 9091\n' >> "$CONSUMER/Taskfile.yaml"
reset_calls
run_task k8s:port-forward
expect_call "port-forward deploy/web 8080:8080" "port-forward: a consumer's own PORT and TARGET_PORT are not the ports forwarded"
reset_calls
run_task k8s:port-forward K8S_PORT=3000 K8S_TARGET_PORT=80
expect_call "port-forward deploy/web 3000:80" "port-forward: forwards the ports K8S_PORT and K8S_TARGET_PORT name"
reset_calls
run_task k8s:port-forward K8S_PORT=3000
expect_call "port-forward deploy/web 3000:3000" "port-forward: K8S_TARGET_PORT is K8S_PORT when not given"

calling doctor '{ K8S_NAMESPACE: jobs, K8S_DEPLOYMENT_NAME: worker }'
reset_calls
run_task go
expect_output "namespace jobs" "on the call: doctor reports the namespace named"
expect_output "deployment worker" "on the call: and the Deployment"

calling restart '{ RESTART_UNREACHABLE: fail }'
FAKE_UNREACHABLE=1 run_task go
expect_status fail "on the call: RESTART_UNREACHABLE is read there too"

# ─── rollout:wait ────────────────────────────────────────────────────────────
# What the cluster holds is read from files: the Deployments a lookup names,
# and per Deployment its images and its chart label. BEHIND counts down the
# looks that still see the old version; sleep is instant.
export STATE="$WORK/state"
mkdir -p "$STATE"
shim sleep ':'
# shellcheck disable=SC2016 # the shim's own variables, written literally
shim kubectl '
case "$*" in
  *" rollout status "*) [ -z "${FAKE_STUCK:-}" ] ;;
  *"-o name"*)
    if [ -n "${FAKE_FORBIDDEN:-}" ]; then echo "Error from server (Forbidden)" >&2; exit 1; fi
    cat "$STATE/names" 2>/dev/null ;;
  *"-o jsonpath="*)
    left=$(cat "$STATE/behind" 2>/dev/null || printf 0)
    if [ "$left" -gt 0 ]; then printf "%s" $((left - 1)) > "$STATE/behind"; kind=old; else kind=new; fi
    case "$*" in *helm*) what=chart ;; *) what=images ;; esac
    for a in "$@"; do case "$a" in deployment.apps/*) name=${a#deployment.apps/} ;; esac; done
    cat "$STATE/$name.$what.$kind" 2>/dev/null ;;
esac'
unset FAKE_NO_DEPLOY FAKE_FORBIDDEN FAKE_UNREACHABLE FAKE_NO_LABELS

# cluster <name> <old|new> <images...> — what a Deployment runs, at one moment.
images() { name=$1 kind=$2; shift 2; printf '%s\n' "$@" > "$STATE/$name.images.$kind"; }
printf 'deployment.apps/web\n' > "$STATE/names"
images web old localhost:5000/web:1.3.0 envoy:v2
images web new localhost:5000/web:1.4.0 envoy:v2
printf 'web-1.3.0' > "$STATE/web.chart.old"
printf 'web-1.4.0_build.7' > "$STATE/web.chart.new"

consumer k8s k8s '{ PROJECT_NAME: web, K8S_NAMESPACE: apps, K8S_CONTEXT: dev }'
reset_calls
run_task k8s:rollout:wait VERSION=1.4.0
expect_status ok "rollout:wait: a Deployment already on VERSION passes"
expect_call "kubectl --context dev -n apps get deploy/web --ignore-not-found -o name" "rollout:wait: looks the component's Deployment up by name, on the pinned context"
expect_call "kubectl --context dev -n apps rollout status deployment.apps/web --timeout=" "rollout:wait: then waits for the roll"
expect_output "1.4.0 rolled out" "rollout:wait: reports the version"

printf 3 > "$STATE/behind"
reset_calls
run_task k8s:rollout:wait VERSION=1.4.0
expect_status ok "rollout:wait: waits while the Deployment still runs the old version"
expect_call "sleep 5" "rollout:wait: looks again after the poll interval"

run_task k8s:rollout:wait VERSION=1.5.0 ROLLOUT_TIMEOUT=0s
expect_status fail "rollout:wait: a version that never arrives fails at the timeout"
expect_output "1.5.0 did not arrive within 0s" "rollout:wait: says the version did not arrive"
expect_output "deployment.apps/web has localhost:5000/web:1.4.0 envoy:v2" "rollout:wait: names what the Deployment runs instead"
refute_output "rolled out" "rollout:wait: does not report a roll that was never waited for"

images web new localhost:5000/web:1.4.0@sha256:abc
run_task k8s:rollout:wait VERSION=1.4.0
expect_status ok "rollout:wait: a tag followed by a digest still matches"
images web new localhost:5000/web:11.4.0
run_task k8s:rollout:wait VERSION=1.4.0 ROLLOUT_TIMEOUT=0s
expect_status fail "rollout:wait: a tag that only ends in VERSION is not VERSION"
images web new localhost:5000/web:1.4.0-rc.1
run_task k8s:rollout:wait VERSION=1.4.0 ROLLOUT_TIMEOUT=0s
expect_status fail "rollout:wait: a longer tag is not VERSION"
images web new localhost:5000/web:1.4.0 envoy:v2

run_task k8s:rollout:wait VERSION=1.4.0+build.7 ROLLOUT_MATCH=chart
expect_status ok "rollout:wait: ROLLOUT_MATCH=chart reads the helm.sh/chart label, + written as _"
run_task k8s:rollout:wait VERSION=1.4.0 ROLLOUT_MATCH=chart ROLLOUT_TIMEOUT=0s
expect_status fail "rollout:wait: a chart label of another version fails"
expect_output "has web-1.4.0_build.7" "rollout:wait: names the chart label it found"
run_task k8s:rollout:wait VERSION=1.4.0 ROLLOUT_MATCH=tag
expect_status fail "rollout:wait: a ROLLOUT_MATCH that is neither image nor chart is refused"

# ROLLOUT_SELECTOR: every Deployment it matches has to arrive.
printf 'deployment.apps/web\ndeployment.apps/worker\n' > "$STATE/names"
images worker new localhost:5000/worker:1.3.0
reset_calls
run_task k8s:rollout:wait VERSION=1.4.0 "ROLLOUT_SELECTOR=app.kubernetes.io/part-of=shop $INJECT" ROLLOUT_TIMEOUT=0s
expect_status fail "rollout:wait: one matched Deployment behind fails the wait"
expect_call "get deploy -l app.kubernetes.io/part-of=shop $INJECT -o name" "rollout:wait: the selector reaches kubectl as one argument"
expect_not_pwned "rollout:wait: selector"
expect_output "deployment.apps/worker has localhost:5000/worker:1.3.0" "rollout:wait: names the Deployment that is behind"
refute_output "deployment.apps/web has" "rollout:wait: does not name the one that arrived"
images worker new localhost:5000/worker:1.4.0
reset_calls
run_task k8s:rollout:wait VERSION=1.4.0 ROLLOUT_SELECTOR=app.kubernetes.io/part-of=shop
expect_status ok "rollout:wait: passes once every matched Deployment is on VERSION"
expect_call "rollout status deployment.apps/worker" "rollout:wait: waits for each matched Deployment's roll"

# ROLLOUT_MIN: a selector matches what exists, so a release that brings
# three is not there while two are.
reset_calls
run_task k8s:rollout:wait VERSION=1.4.0 ROLLOUT_SELECTOR=app.kubernetes.io/part-of=shop ROLLOUT_MIN=3 ROLLOUT_TIMEOUT=0s
expect_status fail "rollout:wait: fewer Deployments than ROLLOUT_MIN is not arrived"
expect_output "matches 2 Deployment(s), ROLLOUT_MIN asks for 3" "rollout:wait: says how many matched and how many were asked for"
refute_call "rollout status" "rollout:wait: no roll is waited for while Deployments are missing"
run_task k8s:rollout:wait VERSION=1.4.0 ROLLOUT_SELECTOR=app.kubernetes.io/part-of=shop ROLLOUT_MIN=2
expect_status ok "rollout:wait: as many Deployments as ROLLOUT_MIN passes"
run_task k8s:rollout:wait VERSION=1.4.0 ROLLOUT_SELECTOR=app.kubernetes.io/part-of=shop ROLLOUT_MIN=0
expect_status fail "rollout:wait: a ROLLOUT_MIN of 0 is refused"
expect_output "ROLLOUT_MIN must be a whole number from 1, got: 0" "rollout:wait: says what ROLLOUT_MIN takes"
run_task k8s:rollout:wait VERSION=1.4.0 ROLLOUT_SELECTOR=app.kubernetes.io/part-of=shop "ROLLOUT_MIN=2$INJECT"
expect_status fail "rollout:wait: a ROLLOUT_MIN that is not a number is refused"
expect_not_pwned "rollout:wait: ROLLOUT_MIN"
run_task k8s:rollout:wait VERSION=1.4.0 ROLLOUT_MIN=3
expect_status ok "rollout:wait: without a selector ROLLOUT_MIN is not read"

# Not there yet is waited for; refused, or stuck, is a failure.
: > "$STATE/names"
run_task k8s:rollout:wait VERSION=1.4.0 ROLLOUT_TIMEOUT=0s
expect_status fail "rollout:wait: a Deployment that never appears fails at the timeout"
expect_output "deploy/web is not there yet" "rollout:wait: says the Deployment is not there"
printf 'deployment.apps/web\n' > "$STATE/names"
reset_calls
FAKE_FORBIDDEN=1 run_task k8s:rollout:wait VERSION=1.4.0
expect_status fail "rollout:wait: a lookup the cluster refuses fails"
refute_call "sleep" "rollout:wait: a refused lookup is not waited on"
FAKE_STUCK=1 run_task k8s:rollout:wait VERSION=1.4.0
expect_status fail "rollout:wait: a roll that does not finish fails"

run_task k8s:rollout:wait VERSION=
expect_status fail "rollout:wait: an empty VERSION is refused"
run_task k8s:rollout:wait VERSION=1.4.0 ROLLOUT_TIMEOUT=soon
expect_status fail "rollout:wait: a ROLLOUT_TIMEOUT that is not a duration is refused"
expect_output "ROLLOUT_TIMEOUT must be a whole number with s, m or h, got: soon" "rollout:wait: the refusal names the value"

calling rollout:wait '{ VERSION: 1.4.0, K8S_NAMESPACE: jobs, K8S_DEPLOYMENT_NAME: worker }'
reset_calls
run_task go
expect_call "-n jobs get deploy/worker" "on the call: rollout:wait watches the Deployment named"
refute_call "-n apps" "on the call: and not the include's namespace"

# ─── images ──────────────────────────────────────────────────────────────────
# The pods and the owners answer as kubectl does under -o json: a List whose
# items carry their own kind. IMAGES_FAIL makes the cluster refuse the pod
# listing.
IMAGES_FIX="$WORK/images"
mkdir -p "$IMAGES_FIX"
export IMAGES_FIX
shim kubectl '
case "$*" in
  *" get pods "*)
    if [ -n "${IMAGES_FAIL:-}" ]; then echo "Error from server (Forbidden)" >&2; exit 1; fi
    cat "$IMAGES_FIX/pods" ;;
  *" get replicasets,jobs "*) cat "$IMAGES_FIX/owners" ;;
  *) exit 0 ;;
esac'
cat > "$IMAGES_FIX/pods" <<'JSON'
{ "apiVersion": "v1", "kind": "List", "items": [
  { "kind": "Pod", "metadata": { "namespace": "apps", "name": "web-6d4f-aaaaa",
      "ownerReferences": [ { "kind": "ReplicaSet", "name": "web-6d4f", "controller": true } ] },
    "spec": { "initContainers": [ { "name": "migrate", "image": "registry.example.com/web:1.4.0" } ],
              "containers": [ { "name": "web", "image": "registry.example.com/web:1.4.0" } ] } },
  { "kind": "Pod", "metadata": { "namespace": "apps", "name": "web-6d4f-bbbbb",
      "ownerReferences": [ { "kind": "ReplicaSet", "name": "web-6d4f", "controller": true } ] },
    "spec": { "initContainers": [ { "name": "migrate", "image": "registry.example.com/web:1.4.0" } ],
              "containers": [ { "name": "web", "image": "registry.example.com/web:1.4.0" } ] } },
  { "kind": "Pod", "metadata": { "namespace": "apps", "name": "report-2911-ccccc",
      "ownerReferences": [ { "kind": "Job", "name": "report-2911", "controller": true } ] },
    "spec": { "containers": [ { "name": "report", "image": "registry.example.com/report:2.0.1" } ] } },
  { "kind": "Pod", "metadata": { "namespace": "apps", "name": "db-1",
      "ownerReferences": [ { "kind": "Node", "name": "worker-1" },
                           { "kind": "Cluster", "name": "db", "controller": true } ] },
    "spec": { "containers": [ { "name": "postgres", "image": "registry.example.com/postgres:18.1" } ] } },
  { "kind": "Pod", "metadata": { "namespace": "apps", "name": "debug" },
    "spec": { "containers": [ { "name": "shell", "image": "busybox:1.37" } ] } }
] }
JSON
cat > "$IMAGES_FIX/owners" <<'JSON'
{ "apiVersion": "v1", "kind": "List", "items": [
  { "kind": "ReplicaSet", "metadata": { "namespace": "apps", "name": "web-6d4f",
      "ownerReferences": [ { "kind": "Deployment", "name": "web", "controller": true } ] } },
  { "kind": "Job", "metadata": { "namespace": "apps", "name": "report-2911",
      "ownerReferences": [ { "kind": "CronJob", "name": "report", "controller": true } ] } },
  { "kind": "Job", "metadata": { "namespace": "apps", "name": "once" } },
  { "kind": "ReplicaSet", "metadata": { "namespace": "other", "name": "web-6d4f",
      "ownerReferences": [ { "kind": "Deployment", "name": "elsewhere", "controller": true } ] } }
] }
JSON

consumer k8s k8s '{ PROJECT_NAME: web, K8S_NAMESPACE: apps, K8S_CONTEXT: dev }'
reset_calls
run_task k8s:images
expect_status ok "images: lists the images in the namespace"
expect_call "kubectl --context dev get pods -n apps --field-selector=status.phase!=Succeeded,status.phase!=Failed -o json" "images: reads the live pods of K8S_NAMESPACE on the pinned context"
expect_call "kubectl --context dev get replicasets,jobs -n apps -o json" "images: and what owns their controllers"
expect_output "NAMESPACE  WORKLOAD        CONTAINER       IMAGE" "images: under a header, in columns"
expect_output "apps       Deployment/web  web             registry.example.com/web:1.4.0" "images: a ReplicaSet's pods are shown under its Deployment"
expect_output "apps       Deployment/web  migrate (init)  registry.example.com/web:1.4.0" "images: init containers are listed and marked"
expect_output "apps       CronJob/report  report          registry.example.com/report:2.0.1" "images: a Job's pods are shown under its CronJob"
expect_output "apps       Cluster/db      postgres        registry.example.com/postgres:18.1" "images: an operator's pods are shown under its resource"
expect_output "apps       Pod/debug       shell           busybox:1.37" "images: a pod nothing owns is shown as itself"
if [ "$(grep -c 'Deployment/web  web ' "$OUT")" = 1 ]; then pass "images: replicas collapse into one line"; else fail "images: replicas collapse into one line"; fi
if [ "$(awk 'NR > 1 { print $2 }' "$OUT" | LC_ALL=C sort -c 2>&1)" = "" ]; then pass "images: rows are sorted"; else fail "images: rows are sorted"; fi
refute_output "Deployment/elsewhere" "images: an owner is followed within the pod's own namespace"
if awk '/ $/ { found = 1 } END { exit !found }' "$OUT"; then fail "images: the last column is not padded"; else pass "images: the last column is not padded"; fi
# The module carries the program as a var; what it prints is what the file
# it is written in prints of the same answers.
if [ "$(jq -rs -f "$LIB_ROOT/k8s/images.jq" "$IMAGES_FIX/pods" "$IMAGES_FIX/owners")" = "$(cat "$OUT")" ]; then
  pass "images: the module runs images.jq"
else
  fail "images: the module's output is not what images.jq prints"
fi
# A consumer fetches the Taskfile alone: nothing beside it is there to read.
mkdir -p "$WORK/alone/k8s"
cp "$LIB_ROOT/k8s/Taskfile.yaml" "$WORK/alone/k8s/Taskfile.yaml"
LIB_ROOT="$WORK/alone" consumer k8s k8s '{ PROJECT_NAME: web, K8S_NAMESPACE: apps, K8S_CONTEXT: dev }'
run_task k8s:images
expect_status ok "images: runs from the Taskfile alone"
expect_output "apps       Deployment/web  web             registry.example.com/web:1.4.0" "images: and prints the same table"
consumer k8s k8s '{ PROJECT_NAME: web, K8S_NAMESPACE: apps, K8S_CONTEXT: dev }'

reset_calls
run_task k8s:images IMAGES_SCOPE=cluster
expect_status ok "images: IMAGES_SCOPE=cluster lists every namespace"
expect_call "get pods --all-namespaces --field-selector=" "images: through --all-namespaces"
refute_call " -n apps" "images: and not the include's namespace"

reset_calls
run_task k8s:images IMAGES_SCOPE=all
expect_status fail "images: an IMAGES_SCOPE that is neither namespace nor cluster is refused"
refute_call "get pods" "images: and nothing is listed"

reset_calls
IMAGES_FAIL=1 run_task k8s:images
expect_status fail "images: a pod listing the cluster refuses fails"
expect_output "could not list the pods in apps" "images: and says so, not that nothing runs"

cp "$IMAGES_FIX/pods" "$IMAGES_FIX/pods.kept"
printf '%s\n' 'not json' > "$IMAGES_FIX/pods"
reset_calls
run_task k8s:images
expect_status fail "images: an answer that is not JSON fails"
expect_output "could not read the pods in apps as JSON" "images: and says what could not be read"
refute_output "no running pod" "images: and is not taken for an empty namespace"

cp "$IMAGES_FIX/owners" "$IMAGES_FIX/owners.kept"
cp "$IMAGES_FIX/pods.kept" "$IMAGES_FIX/pods"
printf '%s\n' 'not json' > "$IMAGES_FIX/owners"
run_task k8s:images
expect_status fail "images: owners that are not JSON fail"
expect_output "could not read what runs in apps as JSON" "images: and says so"
cp "$IMAGES_FIX/owners.kept" "$IMAGES_FIX/owners"

printf '%s\n' '{ "apiVersion": "v1", "kind": "List", "items": [] }' > "$IMAGES_FIX/pods"
reset_calls
run_task k8s:images
expect_status ok "images: no running pod is not an error"
expect_output "no running pod in apps" "images: and says so"
refute_call "replicasets,jobs" "images: nothing more is looked up then"

consumer k8s k8s "{ PROJECT_NAME: web, K8S_NAMESPACE: 'ns$INJECT', K8S_CONTEXT: 'ctx$INJECT' }"
reset_calls
run_task k8s:images
expect_call "kubectl --context ctx$INJECT get pods -n ns$INJECT " "images: the namespace and context reach kubectl as data"
expect_not_pwned "images: namespace and context"

finish
