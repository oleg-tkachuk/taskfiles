#!/usr/bin/env bash
# nomad: the cluster is named and never the CLI's default, a job is submitted
# only as the plan that was saved and read, and a stop names its job whole.
source "$(dirname "$0")/lib.sh"

# Answers as the CLI does, by subcommand. A render is told from a submission
# by -output, and the plan that reads the modify index from the one that is
# shown by -t. Every call also logs the directory it ran in.
shim nomad '
printf "in %s\n" "${PWD##*/}" >> "$CALLS"
case " $* " in
  *" fmt "*) exit "${FAKE_FMT:-0}" ;;
  *" job validate "*)
    case "$*" in *broken*) printf "%s\n" "Job validation errors"; exit 1 ;; esac
    printf "%s\n" "Job validation successful"; exit "${FAKE_VALIDATE:-0}" ;;
  *" job run -output "*) printf "%s\n" "{\"Job\":{\"ID\":\"web\"}}"; exit "${FAKE_RENDER:-0}" ;;
  *" job plan "*" -t "*) printf "%s\n" "${FAKE_INDEX-7}"; exit "${FAKE_PLAN:-1}" ;;
  *" job plan "*) printf "%s\n" "+ Task Group: web (1 create)"; exit "${FAKE_PLAN:-1}" ;;
  *" job run "*) printf "%s\n" "Job registration successful"; exit "${FAKE_RUN:-0}" ;;
  *" job inspect "*) printf "%s\n" "${FAKE_ID-web}"; exit "${FAKE_INSPECT:-0}" ;;
  *" job status "*) printf "%s\n" "ID = web"; exit "${FAKE_STATUS:-0}" ;;
  *" job stop "*) printf "%s\n" "stopped"; exit "${FAKE_STOP:-0}" ;;
esac'

# called_before <a> <b> <case name> — the first call holding a came before the
# first holding b.
called_before() {
  if A=$1 B=$2 awk 'index($0, ENVIRON["A"]) && !a { a = NR } index($0, ENVIRON["B"]) && !b { b = NR } END { exit !(a && b && a < b) }' "$CALLS"; then
    pass "$3"
  else
    fail "$3: '$1' was not called before '$2'"; quoted '    > ' "$CALLS"
  fi
}

# expect_file <path> <case name> / refute_file <path> <case name>
expect_file() { if [ -f "$1" ]; then pass "$2"; else fail "$2: $1 does not exist"; fi; }
refute_file() { if [ -e "$1" ]; then fail "$2: $1 exists"; else pass "$2"; fi; }

ADDR=http://nomad.test:4646
JOBS="$CONSUMER/jobs"
PLANS="$JOBS/.nomad-plan"
SAVED="$PLANS/web.nomad.hcl.json"
INDEX="$PLANS/web.nomad.hcl.index"

mkdir -p "$JOBS/sub"
: > "$JOBS/web.nomad.hcl"
: > "$JOBS/sub/api.nomad"
: > "$JOBS/notes.hcl"
consumer nm nomad '{ NOMAD_DIR: jobs }'

# Nothing here may reach a cluster the caller happens to have configured.
unset NOMAD_ADDR NOMAD_NAMESPACE NOMAD_REGION NOMAD_TOKEN

# ─── fmt ─────────────────────────────────────────────────────────────────────
reset_calls
run_task nm:fmt
expect_status ok "fmt: files in the canonical format pass"
expect_call "nomad fmt -check -recursive ." "fmt: checks every file, and rewrites none"
expect_call "in jobs" "fmt: under NOMAD_DIR"

FAKE_FMT=1 run_task nm:fmt
expect_status fail "fmt: a file the CLI lists fails"

consumer nm nomad '{ NOMAD_DIR: no-such }'
reset_calls
run_task nm:fmt
expect_status fail "fmt: a NOMAD_DIR that is not a directory is refused"
refute_call "nomad" "fmt: and nothing runs"
consumer nm nomad '{ NOMAD_DIR: jobs }'

# ─── validate ────────────────────────────────────────────────────────────────
reset_calls
run_task nm:validate NOMAD_FILE=web.nomad.hcl
expect_status ok "validate: a valid job passes, with no NOMAD_ADDR"
expect_call "nomad job validate web.nomad.hcl" "validate: validates the file named"
expect_call "in jobs" "validate: from NOMAD_DIR, so the file's own relative paths resolve"
refute_call "api.nomad" "validate: and no other"

reset_calls
run_task nm:validate
expect_status ok "validate: with no NOMAD_FILE, every job file passes"
expect_call "nomad job validate ./web.nomad.hcl" "validate: a .nomad.hcl file is a job file"
expect_call "nomad job validate ./sub/api.nomad" "validate: so is a .nomad file, at any depth"
refute_call "notes.hcl" "validate: a bare .hcl file is not"

: > "$JOBS/broken.nomad.hcl"
reset_calls
run_task nm:validate
expect_status fail "validate: one invalid job among valid ones fails"
expect_call "nomad job validate ./web.nomad.hcl" "validate: and the ones after it are still validated"
expect_output "broken.nomad.hcl" "validate: the failure names the file"
rm -f "$JOBS/broken.nomad.hcl"

FAKE_VALIDATE=1 run_task nm:validate NOMAD_FILE=web.nomad.hcl
expect_status fail "validate: a job the CLI rejects fails"

reset_calls
run_task nm:validate NOMAD_FILE=no-such.nomad.hcl
expect_status fail "validate: a NOMAD_FILE that is not there is refused"
refute_call "nomad" "validate: and nothing runs"

mkdir -p "$CONSUMER/empty"
consumer nm nomad '{ NOMAD_DIR: empty }'
run_task nm:validate
expect_status fail "validate: a directory with no job file fails"
expect_output "no job file" "validate: rather than pass by covering nothing"

consumer nm nomad '{ NOMAD_DIR: jobs, NOMAD_JOB_FLAGS: "-var-file=prod.vars.hcl" }'
reset_calls
run_task nm:validate NOMAD_FILE=web.nomad.hcl
expect_call "nomad job validate -var-file=prod.vars.hcl web.nomad.hcl" "validate: NOMAD_JOB_FLAGS reach it"
consumer nm nomad '{ NOMAD_DIR: jobs }'

# ─── plan ────────────────────────────────────────────────────────────────────
# The CLI with no address goes to 127.0.0.1:4646, whatever answers there.
reset_calls
run_task nm:plan NOMAD_FILE=web.nomad.hcl
expect_status fail "plan: no NOMAD_ADDR is refused"
expect_output "NOMAD_ADDR" "plan: says which variable"
refute_call "nomad" "plan: and nothing runs on the CLI's default address"

# Named by the including Taskfile, for a repository with one cluster.
printf 'env:\n  NOMAD_ADDR: %s\n' "$ADDR" >> "$CONSUMER/Taskfile.yaml"
run_task nm:plan NOMAD_FILE=web.nomad.hcl
expect_status ok "plan: a NOMAD_ADDR the including Taskfile sets is one"
if has_line "$INDEX" "$ADDR"; then pass "plan: and is the address the plan is made against"; else fail "plan: the plan was not made against the Taskfile's address"; fi
consumer nm nomad '{ NOMAD_DIR: jobs }'

export NOMAD_ADDR=$ADDR

reset_calls
run_task nm:plan
expect_status fail "plan: no NOMAD_FILE is refused"
refute_call "nomad" "plan: and nothing runs"

reset_calls
run_task nm:plan NOMAD_FILE=web.nomad.hcl
expect_status ok "plan: a plan that holds changes passes"
expect_call "nomad job run -output web.nomad.hcl" "plan: renders the job, submitting nothing"
expect_call "nomad job plan -json -t {{.JobModifyIndex}} .nomad-plan/web.nomad.hcl.json" "plan: reads the modify index of the rendered job"
expect_call "nomad job plan -json .nomad-plan/web.nomad.hcl.json" "plan: and shows the plan of the same file"
called_before " -t " "nomad job plan -json .nomad-plan" "plan: the index is read before the plan is shown, so a change in between fails the apply"
expect_output "+ Task Group: web (1 create)" "plan: shows the plan"
expect_file "$SAVED" "plan: saves the rendered job"
if has_line "$SAVED" '{"Job":{"ID":"web"}}'; then pass "plan: as the CLI rendered it"; else fail "plan: the saved job is not what the CLI rendered"; fi
if [ "$(cat "$INDEX" 2>/dev/null)" = "$(printf '%s\n' 7 "$ADDR" "" "")" ]; then
  pass "plan: saves the index beside it, with the address, namespace and region it was read from"
else
  fail "plan: the saved index is not the index, address, namespace and region"; quoted '    > ' "$INDEX"
fi
if has_line "$PLANS/.gitignore" '*'; then pass "plan: the saved plans ignore themselves in git"; else fail "plan: nothing keeps a saved plan out of git"; fi

FAKE_PLAN=0 run_task nm:plan NOMAD_FILE=web.nomad.hcl
expect_status ok "plan: a plan that moves no allocation passes"
refute_output "no changes" "plan: and is not called unchanged — an update in place exits the same"

# A plan that did not complete leaves nothing for apply to submit — not this
# plan, and not the one before it.
FAKE_PLAN=255 run_task nm:plan NOMAD_FILE=web.nomad.hcl
expect_status fail "plan: a plan that errors fails"
refute_file "$SAVED" "plan: and leaves no saved job"
refute_file "$INDEX" "plan: nor an index"

run_task nm:plan NOMAD_FILE=web.nomad.hcl
reset_calls
FAKE_RENDER=1 run_task nm:plan NOMAD_FILE=web.nomad.hcl
expect_status fail "plan: a job that does not render fails"
refute_call "job plan" "plan: nothing is planned after it"
refute_file "$SAVED" "plan: and the plan saved before it is gone"

FAKE_INDEX='' run_task nm:plan NOMAD_FILE=web.nomad.hcl
expect_status fail "plan: a plan with no modify index fails"
refute_file "$INDEX" "plan: and saves nothing to apply"

reset_calls
run_task nm:plan NOMAD_FILE=../web.nomad.hcl
expect_status fail "plan: a NOMAD_FILE outside NOMAD_DIR is refused"
refute_call "nomad" "plan: and nothing runs"

consumer nm nomad '{ NOMAD_DIR: jobs, NOMAD_JOB_FLAGS: "-var count=2" }'
reset_calls
run_task nm:plan NOMAD_FILE=web.nomad.hcl
expect_call "nomad job run -output -var count=2 web.nomad.hcl" "plan: NOMAD_JOB_FLAGS reach the render"
refute_call "job plan -json -var" "plan: and not the plan, whose job is already rendered"
consumer nm nomad '{ NOMAD_DIR: jobs }'

mkdir -p "$JOBS/sub"
run_task nm:plan NOMAD_FILE=sub/api.nomad
expect_file "$PLANS/sub/api.nomad.json" "plan: a job in a subdirectory is saved under the same path"

# ─── apply ───────────────────────────────────────────────────────────────────
rm -rf "$PLANS"
reset_calls
run_task nm:apply NOMAD_FILE=web.nomad.hcl
expect_status fail "apply: no saved plan is refused"
expect_output "the plan task saves it" "apply: says what makes one"
refute_call "nomad" "apply: and nothing is submitted"

run_task nm:plan NOMAD_FILE=web.nomad.hcl
reset_calls
run_task nm:apply NOMAD_FILE=web.nomad.hcl
expect_status ok "apply: a submission the server takes passes"
expect_call "nomad job run -json -check-index 7 .nomad-plan/web.nomad.hcl.json" "apply: submits the saved job, only while its index is the one planned against"
refute_call "web.nomad.hcl " "apply: and never the file as it is now"
refute_file "$SAVED" "apply: the plan is spent"
refute_file "$INDEX" "apply: and so is its index"

run_task nm:plan NOMAD_FILE=web.nomad.hcl
FAKE_RUN=1 run_task nm:apply NOMAD_FILE=web.nomad.hcl
expect_status fail "apply: a submission the server refuses fails"
refute_file "$SAVED" "apply: and the plan is spent all the same"

run_task nm:plan NOMAD_FILE=web.nomad.hcl
FAKE_RUN=2 run_task nm:apply NOMAD_FILE=web.nomad.hcl
expect_status fail "apply: a job that could not be placed fails"
expect_output "could not be placed" "apply: and is told from a job that was not submitted"

# An index means nothing on another cluster, namespace or region.
run_task nm:plan NOMAD_FILE=web.nomad.hcl
reset_calls
NOMAD_ADDR=http://other.test:4646 run_task nm:apply NOMAD_FILE=web.nomad.hcl
expect_status fail "apply: a plan made against another address is refused"
refute_call "nomad" "apply: and nothing is submitted there"
expect_file "$SAVED" "apply: the plan is kept for the address it was made against"

reset_calls
NOMAD_NAMESPACE=other run_task nm:apply NOMAD_FILE=web.nomad.hcl
expect_status fail "apply: a plan made in another namespace is refused"
refute_call "nomad" "apply: and nothing is submitted"

reset_calls
NOMAD_REGION=other run_task nm:apply NOMAD_FILE=web.nomad.hcl
expect_status fail "apply: a plan made in another region is refused"
refute_call "nomad" "apply: and nothing is submitted"

reset_calls
(unset NOMAD_ADDR; run_task nm:apply NOMAD_FILE=web.nomad.hcl)
expect_status fail "apply: no NOMAD_ADDR is refused"
refute_call "nomad" "apply: and nothing runs"

consumer nm nomad '{ NOMAD_DIR: jobs, NOMAD_RUN_FLAGS: "-detach" }'
reset_calls
run_task nm:apply NOMAD_FILE=web.nomad.hcl
expect_call "nomad job run -json -check-index 7 -detach .nomad-plan/web.nomad.hcl.json" "apply: NOMAD_RUN_FLAGS reach the submission"
consumer nm nomad '{ NOMAD_DIR: jobs }'

consumer nm nomad '{ NOMAD_DIR: jobs, NOMAD_PLAN_DIR: ../out/plans }'
run_task nm:plan NOMAD_FILE=web.nomad.hcl
expect_file "$CONSUMER/out/plans/web.nomad.hcl.json" "plan: NOMAD_PLAN_DIR is where plans are saved, relative to NOMAD_DIR"
reset_calls
run_task nm:apply NOMAD_FILE=web.nomad.hcl
expect_call "-check-index 7 ../out/plans/web.nomad.hcl.json" "apply: and where they are read from"
consumer nm nomad '{ NOMAD_DIR: jobs }'

# ─── stop ────────────────────────────────────────────────────────────────────
reset_calls
run_task nm:stop NOMAD_JOB=web
expect_status fail "stop: no NOMAD_CONFIRM is refused"
refute_call "job stop" "stop: and nothing is stopped"

reset_calls
run_task nm:stop NOMAD_JOB=web NOMAD_CONFIRM=api
expect_status fail "stop: NOMAD_CONFIRM naming another job is refused"
refute_call "job stop" "stop: and nothing is stopped"

reset_calls
run_task nm:stop NOMAD_JOB=web NOMAD_CONFIRM=web
expect_status ok "stop: a job named twice is stopped"
expect_call "nomad job stop web" "stop: stops the job named"
called_before "job status" "job stop" "stop: the job is shown before it is stopped"
expect_output "ID = web" "stop: shows the job"
refute_call "-yes" "stop: the CLI's own question is left to fail a call this did not mean"

# JOB and CONFIRM, the names these inputs had, held by the consumer for its
# own use: Task reads a Taskfile's vars ahead of the command line's, and the
# job stopped was then the consumer's and not the one named.
printf 'vars:\n  JOB: api\n  CONFIRM: api\n' >> "$CONSUMER/Taskfile.yaml"
reset_calls
run_task nm:stop NOMAD_JOB=web NOMAD_CONFIRM=web
expect_status ok "stop: runs beside a consumer's own JOB and CONFIRM"
expect_call "nomad job stop web" "stop: stops the job NOMAD_JOB names"
refute_call "job stop api" "stop: and not the one the consumer's own JOB names"
reset_calls
run_task nm:stop JOB=web CONFIRM=web
expect_status fail "stop: JOB and CONFIRM are not its inputs"
refute_call "job stop" "stop: and they stop nothing"
consumer nm nomad '{ NOMAD_DIR: jobs }'

# The CLI stops the one job a prefix matches.
reset_calls
FAKE_ID=web-frontend run_task nm:stop NOMAD_JOB=web NOMAD_CONFIRM=web
expect_status fail "stop: a prefix of another job's name is refused"
expect_output "web-frontend" "stop: names the job it would have stopped"
refute_call "job stop" "stop: and stops nothing"

reset_calls
FAKE_INSPECT=1 run_task nm:stop NOMAD_JOB=web NOMAD_CONFIRM=web
expect_status fail "stop: a job the cluster does not have fails"
refute_call "job stop" "stop: and stops nothing"

FAKE_STOP=1 run_task nm:stop NOMAD_JOB=web NOMAD_CONFIRM=web
expect_status fail "stop: a stop that errors fails"

reset_calls
(unset NOMAD_ADDR; run_task nm:stop NOMAD_JOB=web NOMAD_CONFIRM=web)
expect_status fail "stop: no NOMAD_ADDR is refused"
refute_call "nomad" "stop: and nothing runs"

consumer nm nomad '{ NOMAD_DIR: jobs, NOMAD_STOP_FLAGS: "-purge -detach" }'
reset_calls
run_task nm:stop NOMAD_JOB=web NOMAD_CONFIRM=web
expect_call "nomad job stop -purge -detach web" "stop: NOMAD_STOP_FLAGS reach the stop"
consumer nm nomad '{ NOMAD_DIR: jobs }'

reset_calls
run_task nm:stop:plan NOMAD_JOB=web
expect_status ok "stop:plan: shows the job"
refute_call "job stop" "stop:plan: and stops nothing"

# ─── nobody to answer ────────────────────────────────────────────────────────
# Every case above runs under --yes, as a pipeline does. Without it, and with
# no terminal to ask, Task cancels a task that has a prompt.
#
# run_unanswered <args...> — run_task, with no --yes.
run_unanswered() {
  status=0
  (cd "$CONSUMER" && task "$@") < /dev/null > "$OUT" 2>&1 || status=$?
  printf '%s' "$status" > "$WORK/last-status"
}

run_task nm:plan NOMAD_FILE=web.nomad.hcl
reset_calls
run_unanswered nm:apply NOMAD_FILE=web.nomad.hcl
expect_status fail "apply, unanswered: fails"
refute_call "nomad" "apply, unanswered: nothing is submitted"
expect_file "$SAVED" "apply, unanswered: the plan is kept"

reset_calls
run_unanswered nm:stop NOMAD_JOB=web NOMAD_CONFIRM=web
expect_status fail "stop, unanswered: fails"
expect_call "job status" "stop, unanswered: the job was shown"
refute_call "job stop" "stop, unanswered: and not stopped"

# ─── images ──────────────────────────────────────────────────────────────────
# The job list answers with what its template prints — after a sentence of the
# CLI's own, as an empty list is answered with one — and each job's inspect
# with the job as -json prints it. NM_LIST_FAIL makes the cluster refuse the
# listing, and NM_INSPECT_BROKEN answers an inspect with what is not JSON.
NM_FIX="$WORK/nomad-images"
mkdir -p "$NM_FIX"
export NM_FIX
cat > "$NM_FIX/web.json" <<'JSON'
{ "ID": "web", "Namespace": "default", "Version": 3, "Status": "running", "Stop": false,
  "TaskGroups": [ { "Name": "app", "Tasks": [
    { "Name": "server", "Driver": "docker", "Config": { "image": "registry.example.com/web:1.4.0" } },
    { "Name": "log", "Driver": "raw_exec", "Config": { "command": "tail" } },
    { "Name": "idle", "Driver": "exec", "Config": null },
    { "Name": "blank", "Driver": "docker", "Config": { "image": "" } } ] } ] }
JSON
cat > "$NM_FIX/api.json" <<'JSON'
{ "ID": "api", "Namespace": "team", "Version": 1, "Status": "dead", "Stop": true,
  "TaskGroups": [ { "Name": "api", "Tasks": [
    { "Name": "http", "Driver": "docker", "Config": { "image": "registry.example.com/api:0.9.0" } } ] } ] }
JSON
cat > "$NM_FIX/other.json" <<'JSON'
{ "ID": "other", "Namespace": "default", "Version": 0, "Status": "running", "Stop": false,
  "TaskGroups": [ { "Name": "x", "Tasks": [ { "Name": "y", "Driver": "docker", "Config": { "image": "busybox:1.37" } } ] } ] }
JSON
shim nomad '
case " $* " in
  *" job status "*)
    if [ -n "${NM_LIST_FAIL:-}" ]; then echo "Error querying jobs" >&2; exit 1; fi
    cat "$NM_FIX/list" ;;
  *" job inspect "*)
    if [ -n "${NM_INSPECT_BROKEN:-}" ]; then echo "not json"; exit 0; fi
    case " $* " in
      *" web ") cat "$NM_FIX/web.json" ;;
      *" api ") cat "$NM_FIX/api.json" ;;
      *) cat "$NM_FIX/other.json" ;;
    esac ;;
esac'
printf 'Some sentence of the CLI\njob\tdefault\tweb\njob\tteam\tapi\n' > "$NM_FIX/list"
export NOMAD_ADDR=$ADDR

reset_calls
run_task nm:images
expect_status ok "images: lists the image of every task"
expect_call "nomad job inspect -namespace default -json web" "images: reads each job in its own namespace"
expect_call "nomad job inspect -namespace team -json api" "images: across namespaces"
expect_output "NAMESPACE  JOB  VERSION  STATUS   TASK        DRIVER    IMAGE" "images: under a header, in columns"
expect_output "default    web  3        running  app/server  docker    registry.example.com/web:1.4.0" "images: a task with its job's version and status"
expect_output "default    web  3        running  app/log     raw_exec  -" "images: a driver that runs no image shows -"
expect_output "team       api  1        stopped  api/http    docker    registry.example.com/api:0.9.0" "images: a stopped job says so"
expect_output "default    web  3        running  app/idle    exec      -" "images: and so does a task with no config"
expect_output "default    web  3        running  app/blank   docker    -" "images: and an image that is empty"
refute_output "Some sentence" "images: the CLI's own sentences are not rows"
if [ "$(awk 'NR > 1' "$OUT" | LC_ALL=C sort -c 2>&1)" = "" ]; then pass "images: rows are sorted"; else fail "images: rows are sorted"; fi
if awk '/ $/ { found = 1 } END { exit !found }' "$OUT"; then fail "images: the last column is not padded"; else pass "images: the last column is not padded"; fi
# The module carries the program as a var; what it prints is what the file
# it is written in prints of the same jobs.
if [ "$(jq -rs -f "$LIB_ROOT/nomad/images.jq" "$NM_FIX/web.json" "$NM_FIX/api.json")" = "$(cat "$OUT")" ]; then
  pass "images: the module runs images.jq"
else
  fail "images: the module's output is not what images.jq prints"
fi
# A consumer fetches the Taskfile alone: nothing beside it is there to read.
mkdir -p "$WORK/alone/nomad"
cp "$LIB_ROOT/nomad/Taskfile.yaml" "$WORK/alone/nomad/Taskfile.yaml"
cp "$CONSUMER/Taskfile.yaml" "$WORK/consumer.kept"
LIB_ROOT="$WORK/alone" consumer nm nomad
run_task nm:images
expect_status ok "images: runs from the Taskfile alone"
expect_output "team       api  1        stopped  api/http    docker    registry.example.com/api:0.9.0" "images: and prints the same table"
cp "$WORK/consumer.kept" "$CONSUMER/Taskfile.yaml"

reset_calls
NM_INSPECT_BROKEN=1 run_task nm:images
expect_status fail "images: a job that is not answered in JSON fails"
expect_output "could not read the jobs at $ADDR as JSON" "images: and says what could not be read"

reset_calls
NM_LIST_FAIL=1 run_task nm:images
expect_status fail "images: a listing the cluster refuses fails"
expect_output "could not list the jobs at $ADDR" "images: and says so, not that nothing runs"
refute_call "job inspect" "images: and reads no job"

printf 'No running jobs\n' > "$NM_FIX/list"
reset_calls
run_task nm:images
expect_status ok "images: no job is not an error"
expect_output "no job at $ADDR" "images: and says so"
refute_call "job inspect" "images: nothing more is read then"

printf 'job\tdefault\t$(touch %s/pwned)\n' "$WORK" > "$NM_FIX/list"
run_task nm:images
if [ -e "$WORK/pwned" ]; then fail "images: a job ID from the server is data"; rm -f "$WORK/pwned"; else pass "images: a job ID from the server is data"; fi

(unset NOMAD_ADDR; reset_calls; run_task nm:images)
expect_status fail "images: no NOMAD_ADDR is refused"
refute_call "nomad" "images: and nothing runs"
unset NOMAD_ADDR

finish
