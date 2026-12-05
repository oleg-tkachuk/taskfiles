#!/usr/bin/env bash
# tasklib: bump moves every pin and every lock together, to a tag the library
# has and whatever the consumer calls VERSION, lock replaces a lock
# only once its downloads succeeded and retries one that lost a race, check
# refuses pins that disagree or a Taskfile its lock does not load — and the
# Renovate preset matches the Taskfile names the module does.
source "$(dirname "$0")/lib.sh"

# What a pin of the library looks like in a consumer, less the ref, and the
# repository it fetches from.
readonly REPO='https://github.com/acme/taskfiles.git'
readonly PIN="$REPO//%s?ref="
readonly OLD=v1.0.0
readonly NEW=v2.0.0
# A tag the library does not have.
readonly UNRELEASED=v3.0.0
# What a consumer's own top-level VERSION holds: its build's, not a tag of the
# library. Task puts a Taskfile's vars above the command line's.
readonly BUILD=c0ffee12
# Where the module keeps a directory's lock, and the fake's file for a ref.
readonly LOCK=.task/remote
lock_file() { printf '%s/git.fake.%s.checksum' "$LOCK" "$1"; }

# The module runs `task` once per Taskfile, always with --remote-cache-dir.
# Those calls are faked; any other is the test's own and goes to the real one.
#
# --download writes a module and its checksum per ref the Taskfile pins, after
# failing FAIL_TIMES times; --offline succeeds when every module is there and,
# as Task does under -v, names each lock file it reads — unless FAKE_SILENT is
# set. Under FAKE_COLOR those lines are coloured as Task colours them in CI,
# the colour starting each line and ending on the next, unless --color=false
# is passed. Under FAKE_GARBLED each line is run into the start of another, as
# writes that interleave leave it: it still starts as one, and names no file.
# A module missing from the cache stops an offline load in Task's own words —
# unless the include that pins it is optional, in any spelling Task takes for
# true or by a merge key, when it is skipped without a word, as Task does
# from 3.55.0. `-t -`
# reads the Taskfile from stdin. A required include of absent.yaml stops the
# load before the cache is reached, as a local file that is not there does.
# Each faked call records whether git's GIT_DIR reached it.
REAL_TASK=$(command -v task)
export REAL_TASK
export FAILS="$WORK/fails"
# shellcheck disable=SC2016 # the shim's own variables, written literally
shim task '
case " $* " in *" --remote-cache-dir "*) ;; *) exec "$REAL_TASK" "$@" ;; esac
printf "GIT_DIR=%s\n" "${GIT_DIR-unset}" >> "$CALLS"
mode="" file="" cache="" on="" off=""
if [ -n "${FAKE_COLOR:-}" ]; then on=$(printf "\\033[35m") off=$(printf "\\033[0m"); fi
while [ $# -gt 0 ]; do
  case "$1" in
    -t) file=$2; shift ;;
    --remote-cache-dir) cache=$2; shift ;;
    --download) mode=download ;;
    --offline) mode=offline ;;
    --color=false) on="" off="" ;;
  esac
  shift
done
if [ "$file" = - ]; then
  file="$(dirname "$FAILS")/stdin.yaml"
  cat > "$file"
fi
if awk "/absent[.]yaml.*optional: false/ { hit = 1 } END { exit !hit }" "$file"; then echo "task: No Taskfile found at \"absent.yaml\"" >&2; exit 1; fi
refs=$(awk "{ ref = \"\"; while (match(\$0, /taskfiles\\.git[^?]*[?]ref=[^\\047\" ]*/)) { ref = substr(\$0, RSTART, RLENGTH); \$0 = substr(\$0, RSTART + RLENGTH) } if (ref != \"\") { sub(/.*ref=/, \"\", ref); print ref } }" "$file" | sort -u)
if [ "$mode" = download ]; then
  left=$(cat "$FAILS" 2>/dev/null || printf 0)
  if [ "$left" -gt 0 ]; then printf "%s" $((left - 1)) > "$FAILS"; echo "failed to clone repository" >&2; exit 1; fi
  for r in $refs; do
    mkdir -p "$cache/remote"
    printf "module at %s\n" "$r" > "$cache/remote/git.fake.$r.yaml"
    shasum -a 256 "$cache/remote/git.fake.$r.yaml" | awk "{ printf \"%s\", \$1 }" > "$cache/remote/git.fake.$r.checksum"
  done
  exit 0
fi
for r in $refs; do
  if [ ! -f "$cache/remote/git.fake.$r.yaml" ]; then
    if awk "/taskfiles[.]git/ && (/optional: (true|yes)/ || /<<: [*]/) { hit = 1 } END { exit !hit }" "$file"; then continue; fi
    printf "task: Taskfile \"https://example.invalid//m?ref=%s\" was not found in the cache. Remove the --offline flag\n" "$r" >&2
    exit 1
  fi
  [ -z "${FAKE_GARBLED:-}" ] || printf "checking cache for \"https://example.invalid//m?ref=%s\" in \"" "$r" >&2
  [ -n "${FAKE_SILENT:-}" ] || printf "%schecking cache for \"https://example.invalid//m?ref=%s\" in \"%s/%s/remote/git.fake.%s.yaml\"\n%s" "$on" "$r" "$PWD" "$cache" "$r" "$off" >&2
done'

# bump asks the library's repository whether it has the tag, with `git
# ls-remote --exit-code`. That call is faked; any other is passed to git. The
# fake has the tags in $TAGS and exits 2 for any other, as git does for a ref
# the remote lacks; under FAKE_UNREACHABLE it fails as git does with no
# network.
REAL_GIT=$(command -v git)
export REAL_GIT
export TAGS="$WORK/tags"
printf '%s\n' "$OLD" "$NEW" > "$TAGS"
# shellcheck disable=SC2016 # the shim's own variables, written literally
shim git '
[ "${1-}" = ls-remote ] || exec "$REAL_GIT" "$@"
if [ -n "${FAKE_UNREACHABLE:-}" ]; then echo "fatal: unable to access the remote: Could not resolve host" >&2; exit 128; fi
for ref in "$@"; do :; done
WANT="${ref#refs/tags/}" awk "\$0 == ENVIRON[\"WANT\"] { found = 1 } END { exit !found }" "$TAGS" || exit 2
printf "0000000000000000000000000000000000000000\t%s\n" "$ref"'

# What a comment showing how to pin looks like: not a pin.
readonly EXAMPLE="  # TASKLIB: '$PIN<tag>'"

# pinned <path> <ref> — a Taskfile at <path> pinning the library at <ref>.
pinned() {
  mkdir -p "$(dirname "$CONSUMER/$1")"
  cat > "$CONSUMER/$1" <<YAML
version: "3"
vars:
$EXAMPLE
  TASKLIB: '$PIN$2'
  OTHER: 'https://github.com/acme/other.git//%s?ref=v9.9.9'
YAML
}

# root [include vars] — the root Taskfile: the module, a pin of its own, and
# a VERSION of its own.
root() {
  consumer tasklib tasklib "${1:-"{}"}"
  printf "vars:\n  TASKLIB: '%s'\n  VERSION: '%s'\n" "$PIN$OLD" "$BUILD" >> "$CONSUMER/Taskfile.yaml"
}

fail_downloads() { printf '%s' "$1" > "$FAILS"; }

expect_file() { if [ -e "$CONSUMER/$1" ]; then pass "$2"; else fail "$2: $1 is not there"; fi; }
refute_file() { if [ -e "$CONSUMER/$1" ]; then fail "$2: $1 is there"; else pass "$2"; fi; }
expect_pin() { if holds "$CONSUMER/$1" "$PIN$2"; then pass "$3"; else fail "$3: $1 does not pin $2"; fi; }

git init -q "$CONSUMER"
root
pinned Taskfile.dev.yaml "$OLD"
pinned api/Taskfile.yaml "$OLD"
# An old lock in both directories, for bump to replace.
for d in . api; do
  mkdir -p "$CONSUMER/$d/$LOCK"
  : > "$CONSUMER/$d/$(lock_file "$OLD")"
done

# ─── bump ────────────────────────────────────────────────────────────────────
# The name bump took before, where the consumer has a VERSION of its own:
# Task hands the module that one, and every pin used to move to it.
run_task tasklib:bump "VERSION=$NEW"
expect_status fail "bump: VERSION is not its input"
expect_output "TASKLIB_VERSION" "bump: names the input it takes"
expect_pin Taskfile.yaml "$OLD" "bump: VERSION moves no pin"

reset_calls
run_task tasklib:bump "TASKLIB_VERSION=$NEW"
expect_status ok "bump: runs"
expect_call "git ls-remote --exit-code --tags -- $REPO refs/tags/$NEW" "bump: asks the library's repository for the tag"
expect_output "✔ ok    · tasklib · 3 Taskfile(s) pin $NEW" "bump: reports the pins it moved, as done"
expect_pin Taskfile.yaml "$NEW" "bump: moves the root pin"
expect_pin Taskfile.dev.yaml "$NEW" "bump: moves a second entry point's pin"
expect_pin api/Taskfile.yaml "$NEW" "bump: moves a component's pin"
if has_line "$CONSUMER/api/Taskfile.yaml" "$EXAMPLE"; then pass "bump: leaves a pin written in a comment alone"; else fail "bump: rewrote a pin written in a comment"; fi
if holds "$CONSUMER/api/Taskfile.yaml" 'other.git//%s?ref=v9.9.9'; then pass "bump: leaves another library's pin alone"; else fail "bump: rewrote another library's pin"; fi
expect_file "$(lock_file "$NEW")" "bump: locks the root at the new ref"
expect_file "api/$(lock_file "$NEW")" "bump: locks a component at the new ref"
refute_file "$(lock_file "$OLD")" "bump: drops the lock the old ref left"
refute_file "api/$(lock_file "$OLD")" "bump: drops a component's old lock"

if holds "$CONSUMER/Taskfile.yaml" "$PIN$BUILD"; then fail "bump: pinned the consumer's own VERSION"; else pass "bump: the consumer's own VERSION is not what it pins"; fi

for bad in "v1&x" "v1 x"; do
  run_task tasklib:bump "TASKLIB_VERSION=$bad"
  expect_status fail "bump: TASKLIB_VERSION '$bad' is refused"
  expect_output "TASKLIB_VERSION must be a tag name" "bump: '$bad' is refused as no tag name"
done
expect_pin Taskfile.yaml "$NEW" "bump: a refused TASKLIB_VERSION rewrites nothing"

# A name the library has no tag of — a commit, a branch, a release not yet
# made — is refused before a file is touched.
reset_calls
run_task tasklib:bump "TASKLIB_VERSION=$UNRELEASED"
expect_status fail "bump: a tag the library does not have is refused"
expect_output "✖ fail  · tasklib · $REPO has no tag $UNRELEASED" "bump: names the repository and the tag it lacks"
expect_pin Taskfile.yaml "$NEW" "bump: a tag the library lacks moves no root pin"
expect_pin api/Taskfile.yaml "$NEW" "bump: nor a component's"
refute_call "--download" "bump: and downloads nothing"

reset_calls
FAKE_UNREACHABLE=1 run_task tasklib:bump "TASKLIB_VERSION=$OLD"
expect_status fail "bump: a repository that cannot be asked is refused"
expect_output "could not ask $REPO for the tag $OLD" "bump: says the repository could not be asked"
expect_output "    fatal: unable to access the remote" "bump: shows what git said, indented"
expect_pin Taskfile.yaml "$NEW" "bump: a repository that cannot be asked moves no pin"
refute_call "--download" "bump: and nothing is downloaded"

# Not set, or set empty: an empty ref would be a pin on the default branch.
run_task tasklib:bump
expect_status fail "bump: no tag named is refused"
expect_output "TASKLIB_VERSION" "bump: says which input names the tag"
run_task tasklib:bump "TASKLIB_VERSION="
expect_status fail "bump: an empty TASKLIB_VERSION is refused"
expect_output "TASKLIB_VERSION must be a tag name" "bump: an empty one is refused as no tag name"
expect_pin Taskfile.yaml "$NEW" "bump: no tag named moves no pin"

# A pin over SSH, as Task spells one: no scheme, and to git a local path.
printf "version: \"3\"\nvars:\n  TASKLIB: 'git@github.com/acme/taskfiles.git//%%s?ref=%s'\n" "$NEW" > "$CONSUMER/api/Taskfile.ssh.yaml"
reset_calls
run_task tasklib:bump "TASKLIB_VERSION=$NEW"
expect_status ok "bump: runs over a pin fetched over SSH"
expect_call "git ls-remote --exit-code --tags -- ssh://git@github.com/acme/taskfiles.git refs/tags/$NEW" "bump: asks a repository pinned over SSH with the scheme git needs"
expect_call "git ls-remote --exit-code --tags -- $REPO refs/tags/$NEW" "bump: asks every repository the Taskfiles pin"
rm -f "$CONSUMER/api/Taskfile.ssh.yaml"

# A repository spelt like an option of git's is handed over as an operand.
printf "version: \"3\"\nvars:\n  TASKLIB: '--upload-pack=x/taskfiles.git//%%s?ref=%s'\n" "$NEW" > "$CONSUMER/api/Taskfile.opt.yaml"
reset_calls
run_task tasklib:bump "TASKLIB_VERSION=$NEW"
expect_call "--tags -- --upload-pack=x/taskfiles.git refs/tags/$NEW" "bump: a repository that starts with a dash follows git's end of options"
rm -f "$CONSUMER/api/Taskfile.opt.yaml"

# ─── check ───────────────────────────────────────────────────────────────────
reset_calls
run_task tasklib:check
expect_status ok "check: agreeing pins with their locks pass"
expect_output "$NEW pinned by 3 Taskfile(s)" "check: names the ref and how many pin it"
expect_call "-v -t Taskfile.yaml --offline" "check: asks Task which lock files it reads"

# The lock itself: a module with no checksum, one that changed after it was
# fetched, and a file no Taskfile reads are each refused.
module="$CONSUMER/api/$LOCK/git.fake.$NEW"
mv "$module.checksum" "$WORK/held.checksum"
run_task tasklib:check
expect_status fail "check: a module with no .checksum beside it is refused"
expect_output "git.fake.$NEW.yaml has no .checksum beside it" "check: names the module with no checksum"
mv "$WORK/held.checksum" "$module.checksum"

printf 'tampered\n' >> "$module.yaml"
run_task tasklib:check
expect_status fail "check: a module that changed after it was fetched is refused"
expect_output "git.fake.$NEW.yaml is not what its .checksum records" "check: names the changed module"
printf 'module at %s\n' "$NEW" > "$module.yaml"

: > "$CONSUMER/api/$(lock_file "$OLD")"
run_task tasklib:check
expect_status fail "check: a lock file no Taskfile reads is refused"
expect_output "git.fake.$OLD.checksum is read by no Taskfile in api" "check: names the file an earlier ref left"
rm -f "$CONSUMER/api/$(lock_file "$OLD")"

# A Task that does not name what it reads: said, not guessed.
: > "$CONSUMER/api/$(lock_file "$OLD")"
FAKE_SILENT=1 run_task tasklib:check
expect_status ok "check: passes when Task does not say which files it read"
expect_output "files left by earlier refs are not checked" "check: says the leftover check was skipped"
rm -f "$CONSUMER/api/$(lock_file "$OLD")"

# A Task told by its environment to colour what it prints: CI=true is enough.
# The lock files are still read out of what it says, so a leftover is still
# found and a clean lock is checked rather than waved through.
: > "$CONSUMER/api/$(lock_file "$OLD")"
FAKE_COLOR=1 run_task tasklib:check
expect_status fail "check: a leftover is still refused when Task would colour its output"
expect_output "git.fake.$OLD.checksum is read by no Taskfile in api" "check: names the leftover when Task would colour its output"
rm -f "$CONSUMER/api/$(lock_file "$OLD")"
reset_calls
FAKE_COLOR=1 run_task tasklib:check
expect_status ok "check: a clean lock passes when Task would colour its output"
refute_output "files left by earlier refs are not checked" "check: the leftover check is not skipped when Task would colour its output"
expect_call "--color=false" "check: asks Task for output without colour"

# What Task said cannot be read as file names: lines run into each other. Every
# file of a lock that is right would otherwise be called left over, in every
# directory at once. Said as what it is, and no file is named.
FAKE_GARBLED=1 run_task tasklib:check
expect_status fail "check: fails when what Task said of the lock cannot be read"
expect_output "could not tell which lock files the Taskfiles in api read" "check: says it could not tell, for each directory"
expect_output "could not tell which lock files the Taskfiles in . read" "check: the root among them"
refute_output "an earlier ref left it" "check: calls no file of a lock it could not read left over"
refute_output "refresh the lock with" "check: and does not ask for a lock that may be right to be refreshed"

run_task tasklib:check
expect_status ok "check: a restored lock passes again"
refute_output "<tag>" "check: a pin written in a comment is not a pin"
expect_call "--offline --remote-cache-dir .task" "check: loads each Taskfile offline, from the lock's directory"
refute_call "--download" "check: downloads nothing"

pinned api/Taskfile.yaml "$OLD"
run_task tasklib:check
expect_status fail "check: pins that disagree are refused"
expect_output "$OLD	api/Taskfile.yaml" "check: names the Taskfile on the other ref"
expect_output "    $OLD	api/Taskfile.yaml" "check: the pins are listed indented under the message"

pinned api/Taskfile.yaml "$NEW"
rm -rf "$CONSUMER/api/.task"
run_task tasklib:check
expect_status fail "check: a Taskfile with no lock is refused"
expect_output "api/Taskfile.yaml does not load from its lock" "check: names the Taskfile that does not load"

# An include marked optional, and not in the lock: Task loads the Taskfile
# without it and says nothing, so the load alone would pass it. Spelled `yes`,
# which Task takes for true and a pattern for `optional: true` would not.
printf "includes:\n  extra: { taskfile: '%s', optional: yes }\n" "$PIN$NEW" >> "$CONSUMER/api/Taskfile.yaml"
reset_calls
run_task tasklib:check
expect_status fail "check: an optional include that is not in the lock is refused"
expect_output "api/Taskfile.yaml marks the include extra optional, and it is not in the lock" "check: names the Taskfile and the optional include with no lock"
expect_output "    task: Taskfile \"https://example.invalid//m?ref=" "check: shows what Task said of the module it did not find, indented"
refute_output "api/Taskfile.yaml does not load from its lock" "check: the Taskfile itself is not called one that does not load"
expect_call "-v -t - --offline --remote-cache-dir .task" "check: loads a Taskfile with an optional include again, from stdin"

# A local include that is optional and absent, read ahead of it: made
# required with the rest it would stop the load before the cache is reached.
# Each optional include is required on its own, so it hides nothing.
printf "  local: { taskfile: ./absent.yaml, optional: true }\n" >> "$CONSUMER/api/Taskfile.yaml"
run_task tasklib:check
expect_status fail "check: an absent optional include does not hide one that is not in the lock"
expect_output "marks the include extra optional" "check: still names the include with no lock"
refute_output "marks the include local optional" "check: an optional local file that is absent is not refused"

# Which includes are optional is yq's to say; without it the check is skipped.
shim yq 'exit 1'
run_task tasklib:check
expect_status ok "check: no yq is a skipped check, not a failure"
expect_output "▲ warn  · tasklib · yq absent — whether the optional includes of api/Taskfile.yaml are in the lock was not checked" "check: says which Taskfile's optional includes were not checked"
refute_output "of Taskfile.yaml are in the lock" "check: without yq, a Taskfile with no optional include is not mentioned"
rm -f "$BIN/yq"

run_task tasklib:lock
run_task tasklib:check
expect_status ok "check: an optional include that is in the lock passes, an absent local one beside it"
refute_output "optional" "check: a locked optional include is not mentioned"

# Optional by a merge key: the include itself never spells the word.
pinned api/Taskfile.yaml "$NEW"
rm -rf "$CONSUMER/api/.task"
printf "x-optional: &optional { optional: true }\nincludes:\n  merged: { <<: *optional, taskfile: '%s' }\n" "$PIN$NEW" >> "$CONSUMER/api/Taskfile.yaml"
run_task tasklib:check
expect_status fail "check: an include made optional by a merge key, and not in the lock, is refused"
expect_output "api/Taskfile.yaml marks the include merged optional, and it is not in the lock" "check: names the include a merge key made optional"
run_task tasklib:lock

# A Taskfile with no optional include is loaded once.
reset_calls
pinned api/Taskfile.yaml "$NEW"
run_task tasklib:check
refute_call "-t - --offline" "check: a Taskfile with no optional include is not loaded a second time"
rm -rf "$CONSUMER/api/.task"

# Tracked, and deleted from the working tree: git still lists it. Reading the
# pins passes it by, and whether it loads is left to the load to say — here
# the shimmed Task loads anything, with its lock back in place.
mkdir -p "$CONSUMER/api/$LOCK"
: > "$CONSUMER/api/$(lock_file "$NEW")"
git -C "$CONSUMER" add api/Taskfile.yaml
mv "$CONSUMER/api/Taskfile.yaml" "$WORK/api-Taskfile.yaml"
run_task tasklib:check
refute_output "open file" "check: reading the pins does not stop at a tracked Taskfile missing from the tree"
refute_output "exit status 2" "check: the missing file is not what fails the check"
mv "$WORK/api-Taskfile.yaml" "$CONSUMER/api/Taskfile.yaml"
git -C "$CONSUMER" rm -q --cached api/Taskfile.yaml

# ─── lock ────────────────────────────────────────────────────────────────────
reset_calls
run_task tasklib:lock
expect_status ok "lock: runs"
expect_file "api/$(lock_file "$NEW")" "lock: writes a lock that was missing"
expect_call "-t Taskfile.dev.yaml --yes --offline=false --download --timeout 1m" "lock: downloads each entry point, whatever offline default is set, with its own timeout"
refute_call "GIT_DIR=/" "lock: no GIT_DIR reaches the download"

reset_calls
GIT_DIR="$CONSUMER/.git" run_task tasklib:lock
expect_status ok "lock: runs under a git hook's environment"
expect_call "GIT_DIR=unset" "lock: clears a hook's GIT_DIR before the download"
refute_call "GIT_DIR=/" "lock: a hook's GIT_DIR reaches no download"

fail_downloads 1
run_task tasklib:lock
expect_status ok "lock: a download that fails once is tried again"
expect_output "trying again" "lock: says it is trying again"

: > "$CONSUMER/$(lock_file "$OLD")"
fail_downloads 99
run_task tasklib:lock
expect_status fail "lock: a download that keeps failing fails the task"
expect_output "its lock is unchanged" "lock: says the lock was left alone"
expect_output "failed to clone repository" "lock: shows what Task said"
expect_output "    failed to clone repository" "lock: Task's own output is indented under the message"
expect_file "$(lock_file "$OLD")" "lock: a failed download leaves the old lock in place"
fail_downloads 0

run_task tasklib:lock TASKLIB_RETRIES=0
expect_status fail "lock: TASKLIB_RETRIES=0 is refused"

# A directory whose Taskfile has no remote include keeps no lock.
mkdir -p "$CONSUMER/docs/$LOCK"
printf 'version: "3"\n' > "$CONSUMER/docs/Taskfile.yaml"
: > "$CONSUMER/docs/$(lock_file "$OLD")"
run_task tasklib:lock
expect_status ok "lock: runs over a Taskfile with no remote include"
refute_file "docs/$LOCK" "lock: removes a lock no include needs"

# TASKLIB_FILES narrows the run to the Taskfiles it names.
root '{ TASKLIB_FILES: [api/Taskfile.yaml] }'
rm -rf "$CONSUMER/.task" "$CONSUMER/api/.task"
run_task tasklib:lock
expect_status ok "lock: runs over TASKLIB_FILES"
expect_file "api/$(lock_file "$NEW")" "lock: locks a Taskfile TASKLIB_FILES names"
refute_file "$LOCK" "lock: leaves a Taskfile TASKLIB_FILES does not name"

# ─── a gate that would check nothing ─────────────────────────────────────────
rm -rf "$CONSUMER/api" "$CONSUMER/docs" "$CONSUMER/Taskfile.dev.yaml"
consumer tasklib tasklib
run_task tasklib:check
expect_status fail "check: no pin anywhere is refused"
expect_output "this gate checks nothing" "check: says it would check nothing"
reset_calls
run_task tasklib:bump "TASKLIB_VERSION=$NEW"
expect_status fail "bump: no pin anywhere is refused"
expect_output "nothing to bump" "bump: says there is no pin to move"
refute_call "git ls-remote" "bump: with no pin there is no repository to ask"

# ─── the Renovate preset names the same files and reads the same pin ─────────
PRESET="$LIB_ROOT/renovate/tasklib.json"
name_re=$(yq -r '.vars._TL_NAME_RE' "$LIB_ROOT/tasklib/Taskfile.yaml")
preset_re=$(yq -p json -o tsv '.customManagers[0].managerFilePatterns[0] | sub("^/"; "") | sub("/$"; "")' "$PRESET")
match_re=$(yq -p json -o tsv '.customManagers[0].matchStrings[0]' "$PRESET")

matches() { NAME=$1 RE=$2 perl -e 'exit($ENV{NAME} =~ /$ENV{RE}/ ? 0 : 1)'; }
for name in Taskfile.yaml taskfile.yml Taskfile.dev.yaml api/Taskfile.yaml a/b/Taskfile.dist.yml; do
  if matches "$name" "$name_re" && matches "$name" "$preset_re"; then pass "preset: $name is a Taskfile to both"; else fail "preset: the module and the preset disagree on $name"; fi
done
for name in Taskfile.yaml.bak tasks/build.yaml MyTaskfile.yaml .github/workflows/ci.yml; do
  if matches "$name" "$name_re" || matches "$name" "$preset_re"; then fail "preset: $name is read as a Taskfile"; else pass "preset: $name is a Taskfile to neither"; fi
done

got=$(LINE="  TASKLIB: 'https://github.com/oleg-tkachuk/taskfiles.git//%s?ref=v14.3.2'" RE=$match_re perl -e 'print "$+{depName} $+{currentValue}" if $ENV{LINE} =~ /$ENV{RE}/')
if [ "$got" = "oleg-tkachuk/taskfiles v14.3.2" ]; then pass "preset: reads the repository and the ref from a pin"; else fail "preset: read '$got' from a pin"; fi
got=$(LINE="go: { taskfile: 'https://github.com/acme/other.git//go?ref=v1.0.0' }" RE=$match_re perl -e 'print "matched" if $ENV{LINE} =~ /$ENV{RE}/')
if [ -z "$got" ]; then pass "preset: another library's pin is not this one's"; else fail "preset: matched another library's pin"; fi

finish
