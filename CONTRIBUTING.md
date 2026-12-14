# Contributing

This is a shared [Task](https://taskfile.dev) module library, included by
other repositories over git — see [README.md](README.md) for what it is and
[RELEASE.md](RELEASE.md) for how a version is cut. This file is about
changing it.

## Local setup

Point a consumer's `TASKLIB` at a checkout beside it, per
[Working on the library itself](README.md#working-on-the-library-itself), so
an edit is visible without cutting a tag.

Install the git hooks once:

```bash
lefthook install
```

The hooks call the same tools CI does: `gitleaks`, `zizmor`, `task` itself.
Without them installed, the pre-commit hook fails loudly rather than passing
silently — see [lefthook.yml](lefthook.yml) for what each hook checks and why.

Releasing needs no local setup at all — it runs entirely in CI (see
[RELEASE.md](RELEASE.md)). [`.github/release/`](.github/release/) holds its
config and a `package.json` that exists only so that workflow installs the
exact `semantic-release` version this repository has pinned.

## The gate

```bash
task lint
```

One command, run by the hooks and by CI alike: every module parses, declares
no var that would shadow a consumer's, runs quiet, and has a README of its own
that README.md links from its Modules table. Run it before opening a PR —
nothing here passes review that this does not pass first.

```bash
task contracts
```

The behaviour tests in `task lint` shim every tool. `task contracts` runs the
gates that read a tool's exit code or output — `security`, `checkov`,
`terraform`, `pulumi`, `nomad` and `packer` — against trivy, hadolint, gitleaks, checkov,
terraform, tofu, pulumi, nomad and packer themselves, from `tests/contracts/`. It is not part of the lint: it needs
those tools, and trivy and the two Terraform CLIs fetch over the network. CI runs
it on every pull request at the versions pinned in `ci.yml`. A change to how a
gate reads a tool's exit code or output comes with a case there.

`k8s:restart` is held there too, against a real API server: an absent
deployment or namespace is skipped, a lookup the server forbids fails. It
needs a cluster it may create a namespace in, named by
`CONTRACTS_KUBE_CONTEXT` — CI makes a kind cluster for it — and is skipped
without one. It works on a copy of your kubeconfig and deletes the namespace
it made.

The `nomad` contract starts a development agent of its own on `127.0.0.1`, on
ports of its own, and stops it. It never uses the CLI's default address.

The `packer` contract builds with the `null` and `file` builders alone: no
plugin is installed, and nothing is made outside its own directory.

## How a module is written

Guards are `preconditions` (with an explanatory `msg`), skips are `status`,
cleanup is `defer`, iteration is `for`, required inputs are `requires`. A
public task that a `status` guard should skip, but that also has a
precondition, needs the precondition split into an internal `_verb` task —
Task evaluates preconditions before it consults `status`, so the two on the
same task fight each other. Multi-line bash blocks were the previous
implementation; they are not the current one.

Every module's variables are `_PREFIX_`-scoped internally (see
[Variable scoping](docs/conventions.md#variable-scoping)) — a bare name declared inside
a module would shadow whatever the consumer set.

A value that reaches a shell goes through `q`: `{{.NAME | q}}`, outside any
quotes, or into a shell variable once (`name={{.NAME | q}}`) and `"$name"`
after that. Inside double quotes a `$(...)` in the value would run. An input
that is shell by contract — a command, verbatim flags — is declared on one
line, `# shell-verbatim: _KUBECTL FLAGS`, and only those may go in unquoted.
`check:quoting` holds every module to this.

Every command in `cmds:` also passes shellcheck, one command at a time, with
each `{{...}}` read as a plain word: `check:shell` runs it, and the codes that
substitution alone produces are listed, with why, in
[scripts/check-shell.sh](scripts/check-shell.sh). Locally a missing shellcheck
is a warning; under CI it fails the gate.

A status line starts with a marker variable — `_PREFIX_RUN`, `_OK`, `_SKIP`,
`_WARN`, `_ERR` — inside quotes, since a marker holds spaces, and never with a
glyph typed into it: see [Logging](docs/conventions.md#logging). `check:markers` holds
every module's definitions to one spelling. A task that prints `_RUN` prints
`_OK` on success; `check:closed` refuses one that does not, unless it is
`interactive: true` or carries a `# start-only: <reason>` comment.

A jq program that is long, or awkward on one line, is written as functions in
`<name>.jq` beside the module's Taskfile. A consumer fetches the YAML alone,
so the module carries the program's text: a `|-` var on the line after a
`# jq-file: <name>.jq` marker, passed on as `jq {{._PREFIX_NAME_JQ | q}}`.
Edit the file and run `task embed`; `check:jq` refuses a var that is not its
file, a file holding `{{`, and `jq -f` or `-L` in a module.

## Commit messages

[Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/),
enforced by a hook: `type(scope): description`, imperative, lowercase, no
trailing period. Types: `feat fix docs style refactor perf test build ci
chore revert security`. Rebase-merge replays every commit onto `main`
unchanged, so this is what a reader of `git log` sees — not collapsed into
whatever the PR was titled.

`semantic-release` (see [RELEASE.md](RELEASE.md)) reads these to decide the
next version automatically once a PR merges, so a commit that removes a task,
an alias or an input needs `!` after the type (`feat(k8s)!: ...`) or a
`BREAKING CHANGE:` footer — Conventional Commits has no type of its own for
that case, and without the marker it reads as an ordinary `feat`. A rename
keeps the old name for a major instead, and is a plain `feat`; see
[Deprecating instead of breaking](RELEASE.md#deprecating-instead-of-breaking).
`check:api` refuses a name the latest release had unless `API_REMOVED` lists
it, and a default that differs from the latest release unless
`API_DEFAULTS_CHANGED` lists the input — see
[A default is part of the API](RELEASE.md#a-default-is-part-of-the-api).

## Opening a PR

`main` is branch-protected — there is no direct push, for anyone, including
the maintainer. Open a PR; CI runs the lint, a consumer smoke test that
includes every module side by side, and a `zizmor` audit of the workflows
themselves. All three are required checks, and the branch merges with rebase
once they pass, so the individual commits land on `main` as you wrote them.

Turn on auto-merge to queue a PR. Protection requires a branch to be up to
date with `main`, and GitHub's own merge queue is not available to a
repository owned by a personal account, so
[`pr-queue.yml`](.github/workflows/pr-queue.yml) stands in for it: after each
merge it rebases the next queued PR that is behind `main`, oldest auto-merge
first, and auto-merge lands it once its checks pass. A PR whose checks are red
is passed over until it is fixed; one that conflicts with `main` is passed
over until it is rebased by hand.

Fill in **Consumer impact** in the description: what someone moving their
`?ref=` to this has to know or do, or "None". It is copied into the release
notes as written — see
[Notes live on GitHub](RELEASE.md#notes-live-on-github-not-in-the-repository).

No label is needed. The release labels each merged PR from its commits, and
the notes sort by that; a `bug`, `enhancement` or `documentation` label put
on by hand is kept.

## Reporting a security issue

Not through a public issue — see [SECURITY.md](SECURITY.md).
