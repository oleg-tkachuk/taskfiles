#!/usr/bin/env bash
# go: values reach go as data, package lists split into one argument per
# pattern, verbatim flag inputs still word-split, and every tool is the pinned
# one before it is PATH's.
source "$(dirname "$0")/lib.sh"

# The go on PATH before any shim stands in for it: the fixture case at the end
# runs deps:update against the real resolver.
real_go=$(command -v go 2>/dev/null || :)

# argv joined with "|", so one argument and two read differently.
argv='printf "%s|" "$0" "$@" >> "$CALLS"; printf "\n" >> "$CALLS"'
# DRIFT names the go subcommand whose -diff has something to report.
export DRIFT="$WORK/drift"
# shellcheck disable=SC2016 # the shim's own $1, written literally
shim_go 'if [ -e "$DRIFT" ] && [ "$(cat "$DRIFT")" = "$1" ]; then printf "%s\n" "-old" "+new"; exit 1; fi'
shim gotestsum "${argv/\$0/gotestsum}"
shim golangci-lint "${argv/\$0/golangci-lint}"

consumer go go
printf 'module example.com/x\n' > "$CONSUMER/go.mod"
: > "$CONSUMER/go.sum"
printf 'package main\n' > "$CONSUMER/main.go"

pwned="$WORK/pwned"
payload="\$(touch $pwned)"
# Package inputs split on spaces by design, so theirs has none.
pkgpayload="\$(:>$pwned)"

run_task --force go:build "PROJECT_NAME=$payload" "GO_MAIN=./cmd/$pkgpayload" "GO_BIN_DIR=out $payload"
expect_status ok "build: runs with a command substitution in its values"
if [ -e "$pwned" ]; then fail "values: a \$( ) in a value ran"; else pass "values: a \$( ) in a value does not run"; fi
expect_call "go|build|-o|out $payload/|./cmd/$pkgpayload|" "build: the bin dir and main package reach go as data"
expect_output "go · build ./cmd/$pkgpayload" "build: the log line prints the value as text"

reset_calls
run_task --force go:build "GO_BUILD_FLAGS=-trimpath -ldflags -s" "GO_MAIN=./cmd/a ./cmd/b"
expect_call "go|build|-trimpath|-ldflags|-s|-o|./bin/|./cmd/a|./cmd/b|" "build: verbatim flags and the package list split into separate arguments"

reset_calls
run_task go:test "GO_PKG=./a/... $pkgpayload"
expect_status ok "test: runs with a command substitution in GO_PKG"
if [ -e "$pwned" ]; then fail "test: a \$( ) in GO_PKG ran"; else pass "test: a \$( ) in GO_PKG does not run"; fi
expect_call "gotestsum|--format|pkgname|--hide-summary|skipped|--|-race|-short|./a/...|$pkgpayload|" "test: default flags split, each package is one argument"

reset_calls
run_task go:test "GO_TEST_FLAGS=-count=1 -run TestX"
expect_call "gotestsum|--format|pkgname|--hide-summary|skipped|--|-count=1|-run|TestX|./...|" "test: verbatim GO_TEST_FLAGS split into separate arguments"

reset_calls
run_task go:test:tagged:compile "GO_TEST_TAGS=integration,$payload"
if [ -e "$pwned" ]; then fail "tags: a \$( ) in GO_TEST_TAGS ran"; else pass "tags: a \$( ) in GO_TEST_TAGS does not run"; fi
expect_call "go|vet|-tags=integration,$payload|./...|" "tags: GO_TEST_TAGS reaches go vet as one argument"

reset_calls
run_task go:lint "GOLANGCI_FLAGS=--timeout 5m"
expect_call "golangci-lint|run|--timeout|5m|./...|" "lint: verbatim GOLANGCI_FLAGS split into separate arguments"

reset_calls
run_task go:bench "BENCH=Foo|$payload"
if [ -e "$pwned" ]; then fail "bench: a \$( ) in BENCH ran"; else pass "bench: a \$( ) in BENCH does not run"; fi
expect_call "go|test|-tags=integration|-run=^\$|-bench=Foo|$payload|-benchtime=1x|./...|" "bench: the pattern reaches go as one argument"
expect_output "✔ ok    · go · go · benchmarks ran" "bench: a run that passed says so"

reset_calls
run_task go:test:integration
expect_call "gotestsum|--format|pkgname|--hide-summary|skipped|--|-race|-timeout=10m|-tags=integration|./...|" "integration: go test's own timeout by default"

reset_calls
run_task go:test:integration "GO_TEST_TIMEOUT=20m $payload" "GO_TEST_JSON=out $payload.json"
if [ -e "$pwned" ]; then fail "integration: a \$( ) in its values ran"; else pass "integration: a \$( ) in its values does not run"; fi
expect_call "gotestsum|--format|pkgname|--hide-summary|skipped|--jsonfile|out $payload.json|--|-race|-timeout=20m $payload|-tags=integration|./...|" "integration: the timeout and the json file reach gotestsum as one argument each"

# Without gotestsum go test keeps no stream: a GO_TEST_JSON fails the run
# rather than leave a consumer to read none, or an earlier run's. PATH holds
# the shims and the system's tools alone, so an installed gotestsum is not
# found.
ln -sf "$(command -v task)" "$BIN/task"
mv "$BIN/gotestsum" "$WORK/gotestsum.off"
reset_calls
PATH="$BIN:/usr/bin:/bin" run_task go:test:integration "GO_TEST_JSON=out.json"
expect_status fail "integration: without gotestsum a GO_TEST_JSON fails the run"
expect_output "go test alone keeps no stream" "integration: without gotestsum the failure says why"
refute_call "go|test|" "integration: without gotestsum no suite runs whose stream is lost"
reset_calls
PATH="$BIN:/usr/bin:/bin" run_task go:test:integration
expect_call "go|test|-race|-timeout=10m|-tags=integration|./...|" "integration: without gotestsum and GO_TEST_JSON, go test runs"
mv "$WORK/gotestsum.off" "$BIN/gotestsum"

# ─── gates that change nothing ───────────────────────────────────────────────
reset_calls
run_task go:tidy:check
expect_status ok "tidy:check: a tidy module passes"
expect_call "go|mod|tidy|-diff|" "tidy:check: asks go for the diff, not the rewrite"
printf mod > "$DRIFT"
run_task go:tidy:check
expect_status fail "tidy:check: a module tidy would change fails"
expect_output "go.mod is not tidy" "tidy:check: says go.mod is not tidy"
expect_output "+new" "tidy:check: shows what tidy would change"

reset_calls
run_task go:fix:check "GO_PKG=./a/... ./b/..." "GO_FIX_FLAGS=-any=false -minmax=false"
expect_status ok "fix:check: code go fix leaves alone passes"
expect_call "go|fix|-diff|-any=false|-minmax=false|./a/...|./b/...|" "fix:check: flags and packages split, and nothing is rewritten"
printf fix > "$DRIFT"
run_task go:fix:check
expect_status fail "fix:check: code go fix would change fails"
expect_output "go fix would change files" "fix:check: says go fix would change files"
expect_output "+new" "fix:check: shows the rewrite"
rm -f "$DRIFT"

# ─── tools: the pinned one first, PATH's after it ────────────────────────────
# PATH holds the shims and the system's tools alone from here on, so a tool
# installed on this machine is not found.
only_shims() { PATH="$BIN:/usr/bin:/bin" run_task "$@"; }
shim gofmt "${argv/\$0/gofmt}"
shim govulncheck "${argv/\$0/govulncheck}"

reset_calls
only_shims go:lint
expect_status ok "lint: runs PATH's golangci-lint when none is pinned"
expect_run golangci-lint "lint: PATH's golangci-lint is the one run"

# GO_TOOLS_PINNED=1: PATH is asked for nothing. A gate fails on a tool nobody
# pinned, and a tool a task can do without is done without.
reset_calls
only_shims go:lint GO_TOOLS_PINNED=1
expect_status fail "pinned: an unpinned golangci-lint fails, though PATH has one"
expect_output "golangci-lint is not pinned by a tool directive, and GO_TOOLS_PINNED=1 leaves PATH out" "pinned: says the tool is not pinned and why PATH does not count"
refute_run golangci-lint "pinned: PATH's golangci-lint is not run"
reset_calls
only_shims go:vuln GO_TOOLS_PINNED=1
expect_status fail "pinned: an unpinned govulncheck fails, though PATH has one"
refute_run govulncheck "pinned: PATH's govulncheck is not run"
reset_calls
only_shims go:test GO_TOOLS_PINNED=1
expect_status ok "pinned: test runs without the unpinned gotestsum"
expect_call "go|test|-race|-short|./...|" "pinned: go test runs in its place"
refute_run gotestsum "pinned: PATH's gotestsum is not run"
reset_calls
only_shims go:lint "GO_TOOLS_PINNED=yes"
expect_status fail "pinned: a GO_TOOLS_PINNED that is neither 1 nor 0 is refused"
expect_output "GO_TOOLS_PINNED must be 1 or 0, got: yes" "pinned: says what GO_TOOLS_PINNED takes"
refute_call "golangci-lint" "pinned: no linter runs on a refused value"

pin_tools golangci-lint gotestsum govulncheck goimports
reset_calls
only_shims go:lint GO_TOOLS_PINNED=1
expect_status ok "pinned: a pinned golangci-lint runs"
expect_call "go|tool|golangci-lint|run|./...|" "pinned: it runs through go tool"
reset_calls
only_shims go:lint "GOLANGCI_FLAGS=--timeout 5m"
expect_call "go|tool|golangci-lint|run|--timeout|5m|./...|" "lint: a pinned golangci-lint runs through go tool, flags split"
refute_run golangci-lint "lint: PATH's golangci-lint is passed over for the pinned one"

reset_calls
only_shims go:vuln
expect_call "go|tool|govulncheck|./...|" "vuln: a pinned govulncheck runs through go tool"
refute_run govulncheck "vuln: PATH's govulncheck is passed over for the pinned one"
expect_status ok "vuln: a clean scan passes"
expect_output "✔ ok    · go · go · no reachable vulnerabilities" "vuln: a clean scan says so"

reset_calls
only_shims go:test
expect_call "go|tool|gotestsum|--format|pkgname|--hide-summary|skipped|--|-race|-short|./...|" "test: a pinned gotestsum runs through go tool"
refute_run gotestsum "test: PATH's gotestsum is passed over for the pinned one"

reset_calls
only_shims go:test:integration "GO_TEST_JSON=out.json"
expect_call "go|tool|gotestsum|--format|pkgname|--hide-summary|skipped|--jsonfile|out.json|" "integration: a pinned gotestsum keeps the json stream"

# GO_TOOL_MODFILE: the pins live in another go.mod.
mkdir -p "$CONSUMER/tools"
printf 'module example.com/tools\n' > "$CONSUMER/tools/go.mod"
reset_calls
only_shims go:lint "GO_TOOL_MODFILE=tools/go.mod"
expect_call "go|tool|-modfile=tools/go.mod|golangci-lint|run|./...|" "modfile: the tool is asked of GO_TOOL_MODFILE"
reset_calls
only_shims go:lint "GO_TOOL_MODFILE=tools/go.mdo"
expect_status fail "modfile: one that does not exist is refused"
expect_output "GO_TOOL_MODFILE names tools/go.mdo, which does not exist" "modfile: the missing file is named"
refute_call "golangci-lint" "modfile: no linter runs when the file is missing"

# GOLANGCI_LINT_MODFILE: the linter's pin lives apart from the other tools'.
mkdir -p "$CONSUMER/lint"
printf 'module example.com/lint\n' > "$CONSUMER/lint/go.mod"
reset_calls
only_shims go:lint "GO_TOOL_MODFILE=tools/go.mod" "GOLANGCI_LINT_MODFILE=lint/go.mod"
expect_status ok "lint modfile: runs with both set"
expect_call "go|tool|-modfile=lint/go.mod|golangci-lint|run|./...|" "lint modfile: golangci-lint is asked of its own go.mod"
refute_call "-modfile=tools/go.mod|golangci-lint" "lint modfile: not of GO_TOOL_MODFILE"
reset_calls
only_shims go:vuln "GO_TOOL_MODFILE=tools/go.mod" "GOLANGCI_LINT_MODFILE=lint/go.mod"
expect_call "go|tool|-modfile=tools/go.mod|govulncheck|./...|" "lint modfile: every other tool is still asked of GO_TOOL_MODFILE"
reset_calls
only_shims go:lint "GOLANGCI_LINT_MODFILE=lint/go.mdo"
expect_status fail "lint modfile: one that does not exist is refused"
expect_output "GOLANGCI_LINT_MODFILE names lint/go.mdo" "lint modfile: the input and the missing file are named"
refute_call "golangci-lint" "lint modfile: no linter runs when the file is missing"

# Neither pinned nor on PATH: a gate fails and says what to install.
pin_tools
mv "$BIN/golangci-lint" "$BIN/govulncheck" "$WORK/"
only_shims go:lint
expect_status fail "lint: no golangci-lint anywhere fails"
expect_output "golangci-lint is not installed" "lint: says golangci-lint is not installed"
only_shims go:vuln
expect_status fail "vuln: no govulncheck anywhere fails"
expect_output "govulncheck is not installed — go get -tool golang.org/x/vuln/cmd/govulncheck" "vuln: says how to pin govulncheck"
mv "$WORK/golangci-lint" "$WORK/govulncheck" "$BIN/"

# fmt: goimports runs when there is one, unless GO_FMT_GOIMPORTS says which.
reset_calls
only_shims go:fmt
expect_status ok "fmt: runs without goimports"
expect_run gofmt "fmt: gofmt runs"
refute_call "goimports|-w" "fmt: no goimports, none run"

reset_calls
only_shims go:fmt GO_FMT_GOIMPORTS=1
expect_status fail "fmt: GO_FMT_GOIMPORTS=1 without goimports fails"
expect_output "goimports is not installed" "fmt: says goimports is not installed"

shim goimports "${argv/\$0/goimports}"
reset_calls
only_shims go:fmt
expect_run goimports "fmt: PATH's goimports runs when it is found"
reset_calls
only_shims go:fmt GO_FMT_GOIMPORTS=0
expect_status ok "fmt: GO_FMT_GOIMPORTS=0 runs"
refute_call "goimports" "fmt: GO_FMT_GOIMPORTS=0 never runs goimports"
expect_output "formatted" "fmt: GO_FMT_GOIMPORTS=0 still reports the gofmt run"

pin_tools goimports
reset_calls
only_shims go:fmt GO_FMT_GOIMPORTS=1
expect_status ok "fmt: GO_FMT_GOIMPORTS=1 with a pinned goimports runs"
expect_call "go|tool|goimports|-w|.|" "fmt: a pinned goimports runs through go tool"
refute_run goimports "fmt: PATH's goimports is passed over for the pinned one"

only_shims go:fmt GO_FMT_GOIMPORTS=yes
expect_status fail "fmt: a GO_FMT_GOIMPORTS that is neither 1 nor 0 is refused"
expect_output "GO_FMT_GOIMPORTS must be 1 or 0, got: yes" "fmt: the refusal names the value"
pin_tools

reset_calls
run_task go:test:coverage "GO_TEST_FLAGS=-p 1"
expect_call "go|test|-p|1|-coverprofile=coverage/cover.out|./...|" "coverage: the unit run's GO_TEST_FLAGS apply"

# GOWORK: off by default, and "auto" is the explicit opt-in to the workspace —
# an empty value cannot be one, `default` reads it as unset.
shim go 'printf "go GOWORK=[%s]\n" "${GOWORK-unset}" >> "$CALLS"'
for case in "default|off|" "auto|auto|GOWORK=auto" "empty|off|GOWORK=" "path|/w/go.work|GOWORK=/w/go.work"; do
  IFS="|" read -r label expected arg <<< "$case"
  expected=${expected/auto/}
  reset_calls
  run_task --force go:compile ${arg:+"$arg"}
  expect_call "go GOWORK=[$expected]" "gowork: $label reaches go as [$expected]"
done

# ─── vuln: GOVULNCHECK_IGNORE ────────────────────────────────────────────────
# What the scan prints and exits with is read from files, so each case says
# what govulncheck found. PATH's govulncheck is the one run: nothing is pinned,
# and go is the shim that knows which tools are.
shim_go
export VULN_OUT="$WORK/vuln.out" VULN_RC="$WORK/vuln.rc"
# shellcheck disable=SC2016 # the shim's own variables, written literally
shim govulncheck 'cat "$VULN_OUT" 2>/dev/null; exit "$(cat "$VULN_RC" 2>/dev/null || printf 0)"'
pin_tools
# scan <exit status> <line...> — what the next govulncheck run reports.
scan() { printf '%s' "$1" > "$VULN_RC"; shift; printf '%s\n' "$@" > "$VULN_OUT"; }
readonly REACHED=3
two_reached() {
  scan "$REACHED" '=== Symbol Results ===' '' 'Vulnerability #1: GO-2026-0001' '    Found in: example.com/a@v1.0.0' '    Fixed in: N/A' '' 'Vulnerability #2: GO-2026-0002' '' 'Your code is affected by 2 vulnerabilities from 1 module.'
}

two_reached
only_shims go:vuln
expect_status fail "ignore: without the input a finding fails, as before"
refute_output "GOVULNCHECK_IGNORE" "ignore: without the input nothing is said of it"
refute_output "✔ ok" "vuln: a finding is not reported as ok"

only_shims go:vuln "GOVULNCHECK_IGNORE=GO-2026-0001 GO-2026-0002"
expect_status ok "ignore: every finding named passes"
expect_output "passed over, by GOVULNCHECK_IGNORE: GO-2026-0001 GO-2026-0002" "ignore: the IDs passed over are printed"
expect_output "Vulnerability #1: GO-2026-0001" "ignore: the scan's own report is still shown"
expect_output "✔ ok    · go · go · nothing reached outside GOVULNCHECK_IGNORE" "ignore: a scan that passed says so"

# The input is a list where an include sets it; the cases around this one
# pass it on the command line, where it can only be a string.
consumer go go "{ GOVULNCHECK_IGNORE: [GO-2026-0001, GO-2026-0002] }"
only_shims go:vuln
expect_status ok "ignore: a list in the include's vars passes every finding it names"
expect_output "passed over, by GOVULNCHECK_IGNORE: GO-2026-0001 GO-2026-0002" "ignore: each ID of the list is printed"
consumer go go "{ GOVULNCHECK_IGNORE: [GO-2026-0001] }"
only_shims go:vuln
expect_status fail "ignore: a finding the list does not name fails"
expect_output "not in GOVULNCHECK_IGNORE: GO-2026-0002" "ignore: the finding missing from the list is named"
consumer go go "{ GOVULNCHECK_IGNORE: [] }"
only_shims go:vuln
expect_status fail "ignore: an empty list passes nothing over"
refute_output "GOVULNCHECK_IGNORE" "ignore: an empty list is the input unset"
consumer go go

only_shims go:vuln "GOVULNCHECK_IGNORE=GO-2026-0001"
expect_status fail "ignore: a finding that is not named fails"
expect_output "not in GOVULNCHECK_IGNORE: GO-2026-0002" "ignore: the unnamed finding is named"
refute_output "passed over" "ignore: nothing is reported as passed over on a failure"
refute_output "✔ ok" "ignore: a failure is not reported as ok"

only_shims go:vuln "GOVULNCHECK_IGNORE=GO-2026-0001 GO-2026-0002 GO-2026-0003"
expect_status fail "ignore: an entry the scan no longer reports fails"
expect_output "drop the entry: GO-2026-0003" "ignore: the stale entry is named"

scan 0 'No vulnerabilities found.'
only_shims go:vuln "GOVULNCHECK_IGNORE=GO-2026-0001"
expect_status fail "ignore: a clean scan makes every entry stale"
expect_output "drop the entry: GO-2026-0001" "ignore: says to drop it"

# A scan that did not run is neither clean nor a finding.
scan 1 'govulncheck: loading packages: cache entry not found'
only_shims go:vuln "GOVULNCHECK_IGNORE=GO-2026-0001"
expect_status fail "ignore: a scan that failed to run fails"
expect_output "loading packages" "ignore: its error is shown"
refute_output "drop the entry" "ignore: a failed scan says nothing about stale entries"
refute_output "passed over" "ignore: a failed scan passes nothing over"
refute_output "✔ ok" "ignore: a failed scan is not reported as ok"
only_shims go:vuln
expect_status fail "vuln: a scan that failed to run fails"
refute_output "✔ ok" "vuln: a failed scan is not reported as ok"

# -show verbose lists what a required module merely contains under the same
# heading; only what the code reaches is held against the list.
scan "$REACHED" '=== Symbol Results ===' '' 'Vulnerability #1: GO-2026-0001' '' '=== Package Results ===' '' '=== Module Results ===' '' 'Vulnerability #1: GO-2026-0009' '' 'Your code is affected by 1 vulnerability from 1 module.'
only_shims go:vuln "GOVULNCHECK_IGNORE=GO-2026-0001"
expect_status ok "ignore: an ID under Module Results is not a finding"

scan "$REACHED" '{"finding":{"osv":"GO-2026-0001"}}'
only_shims go:vuln "GOVULNCHECK_IGNORE=GO-2026-0001"
expect_status fail "ignore: findings in a shape that cannot be read fail"
expect_output "named none under Symbol Results" "ignore: says the output could not be held against the list"

two_reached
reset_calls
only_shims go:vuln "GOVULNCHECK_IGNORE=GO-2026-0001 CVE-2026-1234"
expect_status fail "ignore: an entry that is not a Go vulnerability ID is refused"
expect_output "got: CVE-2026-1234" "ignore: the refused entry is named"
refute_run govulncheck "ignore: no scan runs on a refused list"
only_shims go:vuln "GOVULNCHECK_IGNORE=GO-2026-00x1"
expect_status fail "ignore: an ID with a letter in its number is refused"

# The pinned govulncheck is the one whose findings are read.
pin_tools govulncheck
reset_calls
only_shims go:vuln "GOVULNCHECK_IGNORE=GO-2026-0001"
expect_call "go|tool|govulncheck|./...|" "ignore: a pinned govulncheck runs through go tool"
expect_output "drop the entry: GO-2026-0001" "ignore: and its clean result is what the list is held against"
pin_tools

# deps:update names each direct requirement and each tool at @upgrade, and no
# -u: -u would lift their dependencies past what the requirers ask for. Only
# those with a newer version are named: @upgrade on a current module pins it,
# and a requirer being upgraded may need it higher.
# LISTED is what `go list -m -u … all` answers, a module per line — path,
# indirect, newer version if any — and TOOLS what `go list … tool` does, a
# package and its module per line. Both only with -mod=mod: read-only, go
# list refuses a module whose replaced sibling an earlier module in the same
# run has just raised. `go mod edit -json` says whether there is a tool to ask
# about.
export LISTED="$WORK/listed" TOOLS="$WORK/tools"
# shellcheck disable=SC2016 # the shim's own $1 to $4, written literally
shim_go 'if [ "${1-} ${2-} ${3-} ${4-}" = "list -mod=mod -m -u" ]; then cat "$LISTED"; exit 0; fi
if [ "${1-} ${2-} ${3-}" = "list -mod=mod -f" ]; then cat "$TOOLS"; exit 0; fi
if [ "$*" = "mod edit -json" ] && [ -s "$TOOLS" ]; then printf "%s\n" "{" "	\"Tool\": [" "	]" "}"; exit 0; fi'
printf '%s\n' 'example.com/a false v1.1.0' 'example.com/b false' 'example.com/t true v2.1.0' 'example.com/c true' 'example.com/i true v9.0.0' > "$LISTED"
printf '%s\n' 'example.com/t/cmd/t example.com/t' 'example.com/c/cmd/c example.com/c' > "$TOOLS"
reset_calls
run_task go:deps:update
expect_status ok "deps:update: bumps a module with requirements and a tool"
expect_call "go|get|example.com/a@upgrade|example.com/t/cmd/t@upgrade|" "deps:update: each requirement and tool with a newer version is one @upgrade argument"
refute_call "example.com/b@upgrade" "deps:update: a current requirement is left to the resolver"
refute_call "example.com/c/cmd/c@upgrade" "deps:update: a tool whose module is current is left to the resolver"
refute_call "example.com/i@upgrade" "deps:update: an indirect module that is no tool's is not named"
refute_call "go|get|-u|" "deps:update: dependencies are left to the resolver, not -u"
expect_output "deps bumped" "deps:update: a bump says so"

printf '%s\n' 'example.com/t true v2.1.0' > "$LISTED"
reset_calls
run_task go:deps:update
expect_status ok "deps:update: a module of tools alone still bumps them"
expect_call "go|get|example.com/t/cmd/t@upgrade|" "deps:update: the tools are named when nothing is required directly"

printf '%s\n' 'example.com/b false' 'example.com/c true' > "$LISTED"
reset_calls
run_task go:deps:update
expect_status ok "deps:update: a module with everything current passes"
expect_output "every direct requirement and tool is current — nothing to bump" "deps:update: says everything is current"
refute_call "go|get|" "deps:update: go get never runs without arguments"
refute_call "go|mod|tidy|" "deps:update: nothing bumped, nothing tidied"
refute_output "deps bumped" "deps:update: nothing bumped is not reported as a bump"

printf '%s\n' 'example.com/i true v9.0.0' > "$LISTED"
: > "$TOOLS"
reset_calls
run_task go:deps:update
expect_status fail "deps:update: refuses a module with nothing to bump"
expect_output "lists no direct requirement and no tool" "deps:update: says why"
refute_call "go|get|" "deps:update: go get never runs on a module that lists nothing"

# ─── deps:outdated ───────────────────────────────────────────────────────────
# go list marks a module with a newer version in brackets; those lines are the
# report, and none of them is the all-current line.
shim_go 'case "$*" in "list -u -m all") printf "%s\n" "example.com/a v1.0.0 [v1.1.0]" "example.com/b v2.0.0"; exit 0 ;; esac'
run_task go:deps:outdated
expect_status ok "deps:outdated: a module with an update is a report, not a failure"
expect_output "example.com/a v1.0.0 [v1.1.0]" "deps:outdated: lists the module with a newer version"
refute_output "example.com/b v2.0.0" "deps:outdated: leaves out the module that is current"
refute_output "every dependency current" "deps:outdated: does not call a tree with an update current"
shim_go
run_task go:deps:outdated
expect_output "every dependency current" "deps:outdated: says so when nothing has an update"

# ─── deps:update against the real resolver ───────────────────────────────────
# A file:// proxy serves example.com/req, whose newer release requires a
# pseudo-version of example.com/dep past dep's last tag. Naming dep@upgrade
# beside req@upgrade pins dep at that tag, and go get refuses the pair; left
# unnamed, dep is raised by the resolver. A tool with a newer version moves,
# and one that is current is left alone.
readonly DEP_PSEUDO=v0.7.1-0.20261029223239-5deca1c7dab7
# go list tool, and the tool directive, need go 1.24.
readonly TOOL_MIN_MINOR=24
go_minor() { "$real_go" env GOVERSION | awk -F'[.]' '{ print $2 + 0 }'; }
if [ -z "$real_go" ]; then
  pass "deps:update fixture: skipped, no go on PATH"
elif [ "$(go_minor)" -lt "$TOOL_MIN_MINOR" ]; then
  pass "deps:update fixture: skipped, go older than 1.$TOOL_MIN_MINOR"
else
  PROXY="$WORK/proxy"
  # Each module version as a proxy serves it: .info, .mod and .zip under @v,
  # and the tags alone in @v/list, so a pseudo-version is never latest.
  cat > "$WORK/mkproxy.go" <<'GO'
package main

import (
	"archive/zip"
	"encoding/json"
	"os"
	"path/filepath"
)

func write(root, path, version, gomod string, files map[string]string, tagged bool) {
	dir := filepath.Join(root, path, "@v")
	must(os.MkdirAll(dir, 0o755))
	must(os.WriteFile(filepath.Join(dir, version+".mod"), []byte(gomod), 0o644))
	info, err := json.Marshal(map[string]string{"Version": version, "Time": "2026-10-29T22:32:39Z"})
	must(err)
	must(os.WriteFile(filepath.Join(dir, version+".info"), info, 0o644))
	f, err := os.Create(filepath.Join(dir, version+".zip"))
	must(err)
	z := zip.NewWriter(f)
	files["go.mod"] = gomod
	for name, body := range files {
		w, err := z.Create(path + "@" + version + "/" + name)
		must(err)
		_, err = w.Write([]byte(body))
		must(err)
	}
	must(z.Close())
	must(f.Close())
	if tagged {
		l, err := os.OpenFile(filepath.Join(dir, "list"), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
		must(err)
		_, err = l.WriteString(version + "\n")
		must(err)
		must(l.Close())
	}
}

func must(err error) {
	if err != nil {
		panic(err)
	}
}

func main() {
	root, pseudo := os.Args[1], os.Args[2]
	dep := "module example.com/dep\n\ngo 1.24\n"
	pkg := map[string]string{"dep.go": "package dep\n"}
	write(root, "example.com/dep", "v0.7.0", dep, pkg, true)
	write(root, "example.com/dep", pseudo, dep, map[string]string{"dep.go": "package dep\n"}, false)
	req := func(v string) string { return "module example.com/req\n\ngo 1.24\n\nrequire example.com/dep " + v + "\n" }
	src := func() map[string]string { return map[string]string{"req.go": "package req\n\nimport _ \"example.com/dep\"\n"} }
	write(root, "example.com/req", "v1.0.0", req("v0.7.0"), src(), true)
	write(root, "example.com/req", "v1.1.0", req(pseudo), src(), true)
	cmd := func() map[string]string { return map[string]string{"cmd/t/main.go": "package main\n\nfunc main() {}\n"} }
	for _, v := range []string{"v1.0.0", "v1.1.0"} {
		write(root, "example.com/tool", v, "module example.com/tool\n\ngo 1.24\n", cmd(), true)
	}
	write(root, "example.com/cur", "v1.0.0", "module example.com/cur\n\ngo 1.24\n", map[string]string{"cmd/c/main.go": "package main\n\nfunc main() {}\n"}, true)
}
GO
  (cd "$WORK" && GOFLAGS='' GOWORK=off "$real_go" run mkproxy.go "$PROXY" "$DEP_PSEUDO")

  # The real go from here on, against the proxy alone. -modcacherw lets the
  # EXIT trap remove the module cache with the rest of $WORK.
  ln -sf "$real_go" "$BIN/go"
  export GOPROXY="file://$PROXY" GOSUMDB=off GOTOOLCHAIN=local GOFLAGS=-modcacherw GOMODCACHE="$WORK/modcache" GOPRIVATE='' GONOPROXY='' GONOSUMDB=''
  FIXTURE="$WORK/fixture"
  mkdir -p "$FIXTURE"
  printf '%s\n' 'module example.com/x' '' 'go 1.24' '' 'require (' '	example.com/dep v0.7.0' '	example.com/req v1.0.0' ')' '' 'tool (' '	example.com/cur/cmd/c' '	example.com/tool/cmd/t' ')' > "$FIXTURE/go.mod"
  printf '%s\n' 'package main' '' 'import (' '	_ "example.com/dep"' '	_ "example.com/req"' ')' '' 'func main() {}' > "$FIXTURE/main.go"
  (cd "$FIXTURE" && go mod tidy) > "$OUT" 2>&1
  mv "$CONSUMER/Taskfile.yaml" "$FIXTURE/"
  CONSUMER="$FIXTURE"

  run_task go:deps:update
  expect_status ok "deps:update fixture: a requirer needing a pseudo-version past a current tag bumps"
  refute_output "not example.com/dep@upgrade" "deps:update fixture: the current requirement is not pinned against its requirer"
  if has_line "$FIXTURE/go.mod" "	example.com/dep $DEP_PSEUDO"; then pass "deps:update fixture: the resolver raises the unnamed requirement"; else fail "deps:update fixture: dep is not at $DEP_PSEUDO"; fi
  if has_line "$FIXTURE/go.mod" "	example.com/req v1.1.0"; then pass "deps:update fixture: the requirer moves to its newer release"; else fail "deps:update fixture: req is not at v1.1.0"; fi
  if has_line "$FIXTURE/go.mod" "	example.com/tool v1.1.0 // indirect"; then pass "deps:update fixture: a tool with a newer version moves"; else fail "deps:update fixture: tool is not at v1.1.0"; fi
  if has_line "$FIXTURE/go.mod" "	example.com/cur v1.0.0 // indirect"; then pass "deps:update fixture: a current tool stays"; else fail "deps:update fixture: cur moved"; fi

  cp "$FIXTURE/go.mod" "$WORK/go.mod.bumped"
  run_task go:deps:update
  expect_status ok "deps:update fixture: a second run with everything current passes"
  expect_output "every direct requirement and tool is current" "deps:update fixture: says everything is current"
  if cmp -s "$FIXTURE/go.mod" "$WORK/go.mod.bumped"; then pass "deps:update fixture: a current tree is left as it is"; else fail "deps:update fixture: go.mod changed on a current tree"; fi

  # go list warns on "tool" in a module that has none.
  (cd "$FIXTURE" && go mod edit -droptool example.com/cur/cmd/c -droptool example.com/tool/cmd/t && go mod tidy) > "$OUT" 2>&1
  run_task go:deps:update
  expect_status ok "deps:update fixture: a module without tools passes"
  refute_output "matched no packages" "deps:update fixture: a module without tools draws no go warning"
fi

finish
