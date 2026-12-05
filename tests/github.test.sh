#!/usr/bin/env bash
# github: force-push lifts protection only on the repository it pushes to, and
# a protection it could not restore fails the task.
source "$(dirname "$0")/lib.sh"

shim gh '
case "$*" in
  "api repos/"*"/enforce_admins --jq .enabled") echo true ;;
  "api -X DELETE "*) ;;
  "api -X POST "*) [ -z "${FAKE_RESTORE_FAIL:-}" ] ;;
  *) exit 1 ;;
esac'
shim git '
case "$*" in
  "remote get-url --push "*) echo "${FAKE_PUSH_URL:-${FAKE_REMOTE_URL:-git@github.com:acme/app.git}}" ;;
  "remote get-url "*) echo "${FAKE_REMOTE_URL:-git@github.com:acme/app.git}" ;;
  push*) [ -z "${FAKE_PUSH_FAIL:-}" ] ;;
  *) exit 1 ;;
esac'

consumer github github '{ GH_REPO: acme/app }'

run_task github:force-push GH_REASON=test
expect_status ok "force-push: pushes when the remote is the protected repository"
expect_call "git push --force-with-lease origin HEAD:main" "force-push: pushes to origin by default"
expect_call "gh api -X POST repos/acme/app/branches/main/protection/enforce_admins" "force-push: restores protection"

# REF and REASON, the names these inputs had, held by the consumer for its own
# use: Task reads a Taskfile's vars ahead of the command line's, and what was
# pushed was then the consumer's REF, for a reason nobody gave.
cp "$CONSUMER/Taskfile.yaml" "$WORK/held-Taskfile.yaml"
printf 'vars:\n  REF: v1.0.0\n  REASON: none\n' >> "$CONSUMER/Taskfile.yaml"
reset_calls
run_task github:force-push GH_REASON=test
expect_status ok "force-push: runs beside a consumer's own REF and REASON"
expect_call "git push --force-with-lease origin HEAD:main" "force-push: pushes HEAD, not what the consumer's own REF names"
reset_calls
run_task github:force-push GH_REASON=test GH_REF=fix
expect_call "git push --force-with-lease origin fix:main" "force-push: pushes what GH_REF names"
reset_calls
run_task github:force-push
expect_status fail "force-push: a consumer's own REASON is no reason given"
refute_call "git push" "force-push: and nothing is pushed on it"
run_task github:force-push REASON=test
expect_status fail "force-push: REASON is not its input"
refute_call "git push" "force-push: and it pushes nothing"
cp "$WORK/held-Taskfile.yaml" "$CONSUMER/Taskfile.yaml"

for url in https://github.com/acme/app https://github.com/Acme/App.git git@github.com:acme/app; do
  export FAKE_REMOTE_URL=$url
  run_task github:force-push GH_REASON=test
  expect_status ok "force-push: $url is the protected repository"
done

for url in git@github.com:acme/other.git https://github.com/fork/app.git https://github.com/acme/app-old; do
  export FAKE_REMOTE_URL=$url
  reset_calls
  run_task github:force-push GH_REASON=test
  expect_status fail "force-push: refuses a remote at $url"
  refute_call "gh api -X DELETE" "force-push: lifts nothing when the remote is $url"
done
unset FAKE_REMOTE_URL

# git pushes to a remote's pushurl when it has one: that is what is checked.
export FAKE_PUSH_URL=git@github.com:fork/app.git
reset_calls
run_task github:force-push GH_REASON=test
expect_status fail "force-push: refuses a remote whose push URL is another repository"
refute_call "gh api -X DELETE" "force-push: lifts nothing when the push URL is another repository"
unset FAKE_PUSH_URL

reset_calls
consumer github github '{ GH_REPO: acme/app, GH_REMOTE: upstream }'
run_task github:force-push GH_REASON=test
expect_status ok "force-push: GH_REMOTE names the remote"
expect_call "git remote get-url --push upstream" "force-push: checks the remote it pushes to"
expect_call "git push --force-with-lease upstream HEAD:main" "force-push: pushes to GH_REMOTE"

export FAKE_RESTORE_FAIL=1
run_task github:force-push GH_REASON=test
expect_status fail "force-push: a protection it could not restore fails the task"
expect_output "COULD NOT RESTORE" "force-push: says protection is still off"
unset FAKE_RESTORE_FAIL

export FAKE_PUSH_FAIL=1
reset_calls
run_task github:force-push GH_REASON=test
expect_status fail "force-push: a failed push fails the task"
expect_call "gh api -X POST" "force-push: a failed push still restores protection"
unset FAKE_PUSH_FAIL

finish
