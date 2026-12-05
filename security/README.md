# security — the scans worth running before a release

gitleaks, trivy, govulncheck, golangci-lint, gosec and hadolint, plus buf
breaking on its own. A missing binary
produces an install hint rather than a stack trace, but present-and-failing is
always fatal: a scan that can be silently skipped is a scan that does not exist.

```yaml
includes:
  security: { taskfile: '{{printf .TASKLIB "security"}}', dir: . }
```

`dir: .` is required: it pins the module's commands to the including
component's directory. The namespace above is the convention used across this
workspace — tasks then read `security:<task>`.

## Tasks

| Task | What it does |
|---|---|
| `scan` | Run every scan: secrets, filesystem, Go vuln + lint + SAST, Dockerfiles |
| `lint` | golangci-lint across every Go module, limited to issues new since main |
| `gosec` | gosec — insecure patterns the compiler is happy with; part of `scan` |
| `dockerfile` | hadolint over the Dockerfiles this repository ships |
| `secrets` | gitleaks — committed credentials anywhere in the history |
| `trivy` | trivy — vulnerable dependencies and secrets (blocking) plus IaC misconfig (report-only) |
| `vuln` | govulncheck across every Go module — vulnerabilities the code actually reaches |
| `proto:breaking` | buf breaking — refuse incompatible proto changes against main |

## Inputs

| Var | Default | Meaning |
|---|---|---|
| `GO_MODULES` | `["."]` | list of module directories for the Go scans; one without a `go.mod` is skipped, not failed |
| `DOCKERFILES` | discovered | list of Dockerfiles to lint; set to skip the `find` and lint exactly these |
| `SCAN_EXCLUDE` | vendored + throwaway trees | `find(1)` predicates the Dockerfile discovery skips |
| `HADOLINT_FLAGS` | `--failure-threshold error` | hadolint flags |
| `GOVULNCHECK_FLAGS` | — | extra govulncheck flags |
| `GOLANGCI_FLAGS` | — | extra golangci-lint flags |
| `GITLEAKS_FLAGS` | — | extra gitleaks flags |
| `TRIVY_SUBCOMMAND` | `fs` | `image` to scan a built image instead |
| `TRIVY_SCANNERS` | `--scanners vuln,secret` | which scanners run; `--scanners misconfig` for IaC |
| `TRIVY_TARGET` | `.` | what to scan |
| `TRIVY_SKIP_DIRS` | `[".claude"]` | list of directories trivy walks past — `[.claude, vendor]`; a list replaces the default |
| `TRIVY_FLAGS` | — | extra flags for the `trivy fs` call |
| `TRIVY_CONFIG_FLAGS` | `TRIVY_FLAGS` | extra flags for the `trivy config` call |
| `BUF_BREAKING_FLAGS` | — | extra buf breaking flags |
| `GITLEAKS_BASELINE` | — | findings accepted as known, so the gate reports only new ones |
| `GOSEC_FLAGS` | — | extra gosec flags |
| `GO_TOOL_MODFILE` | — | a `go.mod` whose `tool` directives pin govulncheck, golangci-lint and gosec, when a module's own does not; relative to the include's directory |
| `GOLANGCI_LINT_MODFILE` | — | a `go.mod` that pins golangci-lint alone, when it is kept apart from the other tools; relative to the include's directory |
| `GO_TOOLS_PINNED` | `0` | `1`: a Go tool no `tool` directive pins is not there, and `PATH` is never asked |
| `GOVULNCHECK_IGNORE` | — | list of the vulnerability IDs `vuln` passes over in every module, as govulncheck prints them; one no module reports any longer fails the task |
| `SECURITY_BASE` | `main` | branch the new-findings and breaking gates compare against |

Every tool takes a FLAGS input, appended rather than replacing the invocation:
the flags that make a task a gate — trivy's `--exit-code 1`, the base
golangci-lint measures against — stay where a consumer cannot drop them by
accident, and everything else is theirs to add.

## Examples

```yaml
includes:
  security:
    taskfile: '{{printf .TASKLIB "security"}}'
    dir: .
    vars:
      GO_MODULES: ["backend/api", "backend/worker"]
      SECURITY_BASE: develop
```

```console
$ task security:scan          # secrets · trivy · vuln · lint · gosec · dockerfile
$ task security:secrets       # gitleaks over the whole history
$ task security:proto:breaking
```

## A repository with no Go still gets scanned

Three of the six scans read Go — `vuln`, `lint` and `gosec` — and three apply
to anything: `secrets`, `trivy` and `dockerfile`. `scan` runs `secrets` and
`trivy` first, then the Go ones, then `dockerfile`, and a directory in
`GO_MODULES` without a `go.mod` is skipped with a line saying so:

```
◉ start · sec · gitleaks
✔ ok    · sec · no secrets in history
◉ start · sec · trivy fs .
✔ ok    · sec · trivy clean
○ skip  · sec · govulncheck · . is not a Go module — skipped
○ skip  · sec · golangci-lint · . is not a Go module — skipped
○ skip  · sec · gosec · . is not a Go module — skipped
```

The rule is: **skip when there is nothing to scan, fail when there is
something to scan and the tool is missing.** So a Python repository does not
need govulncheck installed, while a Go repository that lacks it stops with an
install hint rather than passing quietly. The skip is printed rather than done
with `status:`, which is silent — a typo in `GO_MODULES` has to be visible, or
the scan it disables is one nobody notices is gone.

## A pinned tool before PATH's

govulncheck, golangci-lint and gosec each run the one a `tool` directive pins
— in the module's own `go.mod`, or in `GO_TOOL_MODFILE` — and only then the
one on `PATH`. The [`go`](../go/README.md#a-pinned-tool-before-paths) module
follows the same rule, so `go:lint` and `security:lint` cannot run two
versions of one linter. It reads the same two inputs beside it:
`GOLANGCI_LINT_MODFILE`, a `go.mod` for golangci-lint alone, and
`GO_TOOLS_PINNED: "1"`, under which a tool nobody pinned fails the scan
whatever `PATH` holds.

For gosec the pin is more than a version.
Pin gosec in each Go module with `go get -tool github.com/securego/gosec/v2/cmd/gosec`.
gosec reads compiled export data through `golang.org/x/tools`, and a release
binary or an `@latest` install carries the x/tools gosec itself requires — which
can be too old for the Go the module targets, and then every package fails to
type-check. Built from the module's `tool` directive it gets the module's
x/tools instead. A module without one falls back to a gosec on `PATH`.

## gosec on a large module

gosec starts one worker per core, and each loads the module's whole typed
package graph. With a large generated SDK among the dependencies that is more
memory than a laptop has, and the scan swaps instead of finishing. Cap the
workers where that happens:

```yaml
vars: { GOSEC_FLAGS: '-concurrency=4' }
```

## Python and Node dependencies are trivy's job

There is no separate scan for them, and adding one made coverage worse rather
than better: `pip-audit` reads a project only when it declares PEP 621
`[project]` metadata, which 4 of this workspace's 19 Python projects do, while
`trivy fs` reads `poetry.lock` and `uv.lock` directly and covers all of them.
`pnpm-lock.yaml` likewise. So `trivy` is the dependency scan for everything
that is not Go, and `vuln` is the one for Go, where govulncheck's reachability
analysis says something trivy cannot.

A finding with no fixed version would keep `vuln` red until upstream ships
one. `GOVULNCHECK_IGNORE` names the IDs to pass over, in every module; the
[`go`](../go/README.md#a-finding-nobody-can-fix-yet) module reads the same
input and says what it does. Here the list is held against all the modules
together: an entry is stale, and fails the task, only when none of them
reports it.

## Two defaults chosen so the gates can pass

**hadolint blocks on errors only.** Its out-of-the-box threshold flags every
note; across this workspace that is 113 findings in 48 Dockerfiles, of which 3
are errors. A gate that is red everywhere the day it lands is one people learn
to skip. The rest still print. Tighten with
`HADOLINT_FLAGS: --failure-threshold warning` once a repository has caught up.

## Why lint is new-findings-only

Whole-repo mode on a codebase with years of accumulated findings is a permanently
red gate that everyone learns to ignore. `--new-from-merge-base=$SECURITY_BASE` is a gate
that can actually stay green. The full audit is still one command away:
`golangci-lint run ./...`.

## trivy config is report-only

Misconfiguration findings are dense and noisy, and blocking on them would stop
every release for a Kubernetes default. Vulnerabilities and secrets block;
misconfiguration reports.

Infrastructure policy scanning lives in [`checkov`](../checkov/README.md): it
asks a different question of a different tree, and a repository usually has one
or the other.

## The secrets gate says where, with the values redacted

`gitleaks` is called with both `--redact` and `-v`, and the pair is deliberate.
`--redact` keeps the secret out of the log — the `Secret` and `Finding` fields
print as `REDACTED`, so a CI log is not a second copy of the credential. `-v` is
what makes a finding actionable: the rule, the file, the line and the commit.

Without `-v` the tool reports a count and nothing else:

```
WRN leaks found: 2
```

That is a gate that fails without saying on what. It cost a manual re-run
against a consumer to learn that the two findings were a `jwt` and a
`generic-api-key` in two overlay files, committed months earlier — information
the gate already had and threw away.

## Two trivy calls, two flag sets

`trivy` is invoked twice here — `fs` for dependencies and secrets, `config` for
IaC misconfiguration — and a flag that belongs to one is an error on the other.
So `config` reads `TRIVY_CONFIG_FLAGS`, falling back to `TRIVY_FLAGS`.

It did not read anything at all before, which is worth saying because of how it
failed: a repository that set `TRIVY_FLAGS: --ignorefile .trivyignore.yaml` and
then wrote `misconfigurations:` entries into that file got no error and no
effect. The entries sat there looking like a decision that had been taken, and
the same findings kept being reported.


---

Part of [taskfiles](../README.md).
