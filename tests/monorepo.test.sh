#!/usr/bin/env bash
# monorepo: MONOREPO_TARGET runs in every component, and a fan-out that cannot run —
# no components, an empty MONOREPO_TARGET, a component that is not one — is refused
# rather than passing or recursing into the root Taskfile.
source "$(dirname "$0")/lib.sh"

# Two components; each records which task ran where.
for c in api web; do
  mkdir -p "$CONSUMER/$c"
  cat > "$CONSUMER/$c/Taskfile.yaml" <<YAML
version: "3"
silent: true
tasks:
  test: printf '%s\n' "ran test in $c" >> "$CALLS"
YAML
done

consumer mono monorepo '{ COMPONENTS: [api, web] }'
run_task mono:test
expect_status ok "each: runs in every component"
expect_call "ran test in api" "each: runs MONOREPO_TARGET in the first component"
expect_call "ran test in web" "each: runs MONOREPO_TARGET in the second component"

# TARGET, the name this input had, held by the consumer for its own use: Task
# reads a Taskfile's vars ahead of the command line's, and the task run in
# each component was then the consumer's and not the one named.
printf 'vars:\n  TARGET: lint\n' >> "$CONSUMER/Taskfile.yaml"
reset_calls
run_task mono:each MONOREPO_TARGET=test
expect_status ok "each: runs beside a consumer's own TARGET"
expect_call "ran test in api" "each: runs the task MONOREPO_TARGET names"
reset_calls
run_task mono:each TARGET=test
expect_status fail "each: TARGET is not its input"
refute_call "ran test" "each: and it runs nothing"
consumer mono monorepo '{ COMPONENTS: [api, web] }'

reset_calls
run_task mono:each MONOREPO_TARGET=
expect_status fail "each: an empty MONOREPO_TARGET is refused"
refute_call "ran test" "each: nothing runs on an empty MONOREPO_TARGET"

consumer mono monorepo '{ COMPONENTS: [] }'
run_task mono:test
expect_status fail "each: an empty COMPONENTS is refused"
expect_output "COMPONENTS is empty" "each: says COMPONENTS is empty"

# A typo must not fall back to the parent directory and recurse into the root.
consumer mono monorepo '{ COMPONENTS: [api, wbe] }'
reset_calls
run_task mono:test
expect_status fail "each: a component that is not a directory is refused"
expect_output "wbe(no such directory)" "each: names the component that is not there"
refute_call "ran test" "each: nothing runs when a component is missing"

mkdir -p "$CONSUMER/docs"
consumer mono monorepo '{ COMPONENTS: [api, docs] }'
run_task mono:test
expect_status fail "each: a directory with no Taskfile is refused"
expect_output "docs(no Taskfile)" "each: names the directory with no Taskfile"

# A component is a directory Task finds a Taskfile in, under any name it takes.
for taskfile in Taskfile.dist.yml Taskfile.dist.yaml; do
  mv "$CONSUMER/web/Taskfile.yaml" "$CONSUMER/web/$taskfile"
  consumer mono monorepo '{ COMPONENTS: [api, web] }'
  reset_calls
  run_task mono:test
  expect_status ok "each: a component holding only a $taskfile is one"
  expect_call "ran test in web" "each: runs MONOREPO_TARGET from a $taskfile"
  mv "$CONSUMER/web/$taskfile" "$CONSUMER/web/Taskfile.yaml"
done

# registry:check: 200, 401 and 403 mean the registry answered.
consumer mono monorepo '{ COMPONENTS: [api] }'
for code in 200 401 403; do
  shim curl "printf $code"
  run_task mono:registry:check
  expect_status ok "registry:check: $code is reachable"
done
shim curl 'printf 000'
run_task mono:registry:check
expect_status fail "registry:check: no answer is unreachable"
refute_output ":443" "registry:check: the refusal names no port the registry was never asked on"

# A plain-HTTP registry, as the default localhost:5000 one is, answers too.
shim curl 'case "$*" in *https://*) printf 000 ;; *) printf 200 ;; esac'
run_task mono:registry:check
expect_status ok "registry:check: a registry answering over plain http is reachable"

# ─── doctor: the shared vars pool ─────────────────────────────────────────────
# A root Taskfile that includes its components puts all their top-level vars in
# one pool: a name one declares is what the others read, and which of two
# declarations wins is not stable — for the components that declare it too.
# Only a name every component declares with ONE value is safe.
# pool_root <c's Taskfile body> — a root including this module and three
# components; a declares DOCKERFILE and PORT, b declares PORT.
pool_root() {
  mkdir -p "$CONSUMER/a" "$CONSUMER/b" "$CONSUMER/c"
  printf 'version: "3"\nvars:\n  DOCKERFILE: ./deploy/Dockerfile\n  PORT: "8080"\n' > "$CONSUMER/a/Taskfile.yaml"
  printf 'version: "3"\nvars:\n  PORT: "8081"\n' > "$CONSUMER/b/Taskfile.yaml"
  printf '%s\n' "$1" > "$CONSUMER/c/Taskfile.yml"
  cat > "$CONSUMER/Taskfile.yaml" <<YAML
version: "3"
silent: true
includes:
  mono: { taskfile: '$LIB_ROOT/monorepo', dir: ., vars: { COMPONENTS: [a, b, c] } }
  a: { taskfile: ./a, dir: ./a }
  b: { taskfile: ./b/Taskfile.yaml, dir: ./b }
  c: ./c
YAML
}

pool_root 'version: "3"
vars:
  PORT: "8082"'
run_task mono:doctor
expect_status ok "doctor: a name only some components declare is a warning, not a failure"
expect_output "DOCKERFILE is declared at the top level of a only" "doctor: names the input and who declares it"
expect_output "PORT is declared at the top level of a b c with different values" "doctor: a name declared with different values is reported, with who declares it"
refute_output "_MONO_" "doctor: the library module's own vars are not components'"

pool_root 'version: "3"
vars:
  DOCKERFILE: ./Dockerfile
  PORT: "8082"'
printf 'version: "3"\nvars:\n  DOCKERFILE: ./Dockerfile\n  PORT: "8081"\n' > "$CONSUMER/b/Taskfile.yaml"
run_task mono:doctor
expect_output "DOCKERFILE is declared at the top level of a b c with different values" "doctor: every component declaring a name does not make it safe when the values differ"
refute_output "only —" "doctor: a name every component declares is not reported as partial"

# One value everywhere is the one shape with nothing to leak.
for c in a b; do printf 'version: "3"\nvars:\n  DOCKERFILE: ./Dockerfile\n  PORT: "8082"\n' > "$CONSUMER/$c/Taskfile.yaml"; done
run_task mono:doctor
expect_status ok "doctor: one value in every component passes"
expect_output "no top-level var can reach one component from another" "doctor: a pool with one value per name says so"
refute_output "is declared at the top level" "doctor: nothing is reported for it"

# A directory include reads the file Task itself reads there: Taskfile.yml
# before Taskfile.yaml, and either before a .dist one. The other file's vars
# reach no pool.
STRAY='version: "3"
vars:
  PORT: "9999"'
printf '%s\n' "$STRAY" > "$CONSUMER/a/Taskfile.dist.yaml"
run_task mono:doctor
expect_output "no top-level var can reach one component from another" "doctor: a Taskfile.dist.yaml beside a Taskfile.yaml is not the one read"
rm -f "$CONSUMER/a/Taskfile.dist.yaml"

printf '%s\n' "$STRAY" > "$CONSUMER/c/Taskfile.yaml"
run_task mono:doctor
expect_output "no top-level var can reach one component from another" "doctor: a Taskfile.yaml beside a Taskfile.yml is not the one read"
rm -f "$CONSUMER/c/Taskfile.yaml"

mv "$CONSUMER/c/Taskfile.yml" "$CONSUMER/c/Taskfile.dist.yml"
printf '%s\n' "$STRAY" > "$CONSUMER/c/Taskfile.dist.yaml"
run_task mono:doctor
expect_output "no top-level var can reach one component from another" "doctor: a Taskfile.dist.yaml beside a Taskfile.dist.yml is not the one read"
rm -f "$CONSUMER/c/Taskfile.dist.yaml"
mv "$CONSUMER/c/Taskfile.dist.yml" "$CONSUMER/c/Taskfile.yml"

# Without yq the check cannot read the includes, and says so.
shim yq 'exit 1'
run_task mono:doctor
expect_status ok "doctor: no yq is a skipped check, not a failure"
expect_output "yq absent" "doctor: says the shared-vars check was skipped"
rm -f "$BIN/yq"
rm -rf "$CONSUMER/a" "$CONSUMER/b" "$CONSUMER/c"

finish
