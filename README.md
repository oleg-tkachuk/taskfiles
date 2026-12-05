![A Taskfile pinned to a tag includes the release and go modules over git, and task --list shows their tasks. Headline: "Delete your per-repo scripts. We kept them all for you."](docs/assets/social-preview@2x.png)

# taskfiles

[![release](https://img.shields.io/github/v/release/oleg-tkachuk/taskfiles?sort=semver&label=release)](https://github.com/oleg-tkachuk/taskfiles/releases/latest)
[![ci](https://github.com/oleg-tkachuk/taskfiles/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/oleg-tkachuk/taskfiles/actions/workflows/ci.yml)
[![Task 3.54+](https://img.shields.io/badge/Task-3.54%2B-29BEB0?logo=task&logoColor=white)](https://taskfile.dev/docs/installation)
[![license: MIT](https://img.shields.io/github/license/oleg-tkachuk/taskfiles?label=license)](LICENSE)

Reusable [Task](https://taskfile.dev) modules that repositories include over
git, pinned to a tag: one toolkit to build, test, run CI and release, instead
of per-repo Makefiles and scripts.

- **One release chain:** git-derived SemVer, idempotent image and Helm chart
  publishing, cosign signing with SBOM.
- **Safe by construction:** quoted shell inputs, lint gates for scoping and
  parity, behaviour tests.
- **Public API:** modules released automatically under strict SemVer.

Requires [Task](https://taskfile.dev/docs/installation) **3.54+**. Remote
Taskfiles are stable from 3.53, with no experiment flag to set; 3.54 is the
floor because earlier versions clone git includes into a shared temporary
directory, where another local user can plant a Taskfile that runs in place of
a module (GHSA-679p-658w-m3wr, fixed in
[3.54.0](https://github.com/go-task/task/releases/tag/v3.54.0)).

See [demo/](demo/README.md) for a working example — one small Go service
taken from `go test` to a signed, running deployment using six of these
modules, walkthrough included.

For a real consumer rather than a constructed one, see
[`oleg-tkachuk/hetzner-iac`](https://github.com/oleg-tkachuk/hetzner-iac/blob/abc50de2f21afa42c10ffa4e598bbe945a92e1b2/Taskfile.yaml) —
a Talos/Pulumi platform on Hetzner Cloud. It includes four of these modules,
trims three with `excludes:`, says why `k8s` is left out, and resolves the
`hcloud` selector and token by running a program, because neither can be a
constant. Pinned to a commit, so it cannot drift from what is said here.
[`oleg-tkachuk/paladin`](https://github.com/oleg-tkachuk/paladin/blob/7ccd9db77e0991f01492fe35b68ce738d69a4376/Taskfile.yaml)
is another, split into three entry points by who runs the command.

- [Using it](#using-it)
  - [Working on the library itself](#working-on-the-library-itself)
    - [Workflows are audited](#workflows-are-audited)
    - [How a module is written](#how-a-module-is-written)
- [Modules](#modules)
  - [Languages and code](#languages-and-code)
  - [Scans](#scans)
  - [Release](#release)
  - [Kubernetes](#kubernetes)
  - [Infrastructure](#infrastructure)
  - [The repository itself](#the-repository-itself)
  - [Local development](#local-development)
    - [Local clusters](#local-clusters)
- [Conventions](#conventions)
  - [Variable scoping](#variable-scoping)
  - [A monorepo runs its components, it does not include them](#a-monorepo-runs-its-components-it-does-not-include-them)
  - [When a module's values are decided](#when-a-modules-values-are-decided)
  - [Task naming](#task-naming)
  - [A task you don't need](#a-task-you-dont-need)
  - [A value for one machine](#a-value-for-one-machine)
  - [An empty value turns nothing off](#an-empty-value-turns-nothing-off)
  - [Include naming](#include-naming)
  - [Logging](#logging)
  - [Versioning](#versioning)
  - [Every tool invocation takes flags](#every-tool-invocation-takes-flags)
  - [Secrets are marked](#secrets-are-marked)
  - [Commit the remote lock](#commit-the-remote-lock)
    - [Moving the pin](#moving-the-pin)
    - [Run offline by default](#run-offline-by-default)
    - [In a git hook](#in-a-git-hook)
  - [Idempotency](#idempotency)
- [License](#license)

## Using it

```yaml
version: "3"
silent: true

vars:
  TASKLIB: 'https://github.com/oleg-tkachuk/taskfiles.git//%s?ref=v14.6.0'
  PROJECT_NAME: '{{.PROJECT_NAME | default "orders-api"}}'
  IMAGE_NAMESPACE: '{{.IMAGE_NAMESPACE | default "acme"}}'
  K8S_NAMESPACE: '{{.K8S_NAMESPACE | default "acme"}}'

includes:
  release: { taskfile: '{{printf .TASKLIB "release"}}', dir: . }
  k8s:     { taskfile: '{{printf .TASKLIB "k8s"}}', dir: . }
  go:      { taskfile: '{{printf .TASKLIB "go"}}', dir: . }

tasks:
  deploy:  { cmds: [{ task: release:deploy }] }
  restart: { cmds: [{ task: k8s:restart }] }
  test:    { cmds: [{ task: go:test }] }
```

`dir: .` is required on every include — it pins the module's commands to the
including component's directory.

This is one component's Taskfile. In a repository with several, each keeps
one like it and the root **runs** them, it does not include them: included,
one component reads another's `PROJECT_NAME` in a share of its runs and
publishes under it. See
[A monorepo runs its components](#a-monorepo-runs-its-components-it-does-not-include-them)
before writing the root.

The three names above `includes:` are inputs, not decoration. A module never
declares a bare input name — a var declared inside an included file *shadows*
the including file's value of the same name — so it reads
`{{.PROJECT_NAME | default "service"}}` instead, and the consumer sets the value
once at file level where every include sees it. Drop them and the image
becomes `localhost:5000/service` and `k8s:restart` rolls something in
`default`. See [Variable scoping](#variable-scoping).

**Pin a tag.** Not a branch, or your build changes when someone else commits —
and never a commit SHA: Task clones with `--depth 1`, and git refuses a bare
SHA with that flag. The tag above is an example; the current one, and what
moving to it costs, is on the
[releases page](https://github.com/oleg-tkachuk/taskfiles/releases).

A removal is a major bump — these modules are a public API, and `?ref=` is the
only thing between a removal here and your Taskfile. A rename is not: the old
task name stays as an alias, and an old input name is still read, for one
major, so moving to the release that renames something costs nothing until the
next one. Adding a task or an input is a minor; a fix is a patch. The policy,
and how a release is cut, is in [RELEASE.md](RELEASE.md).

### Working on the library itself

Point `TASKLIB` at a checkout beside your repository. The `%s` stays; only
what surrounds it changes, so the include lines are identical either way and an
edit to the library is visible without cutting a tag:

```yaml
vars:
  TASKLIB: '../taskfiles/%s'
```

`TASKLIB` holds the whole path with a `%s` where the module goes, and each
include fills it in with `printf` — Task's own template function, evaluated
while the include graph is built, not a shell call. One variable rather than a
base and a suffix, and the version written once.

It has to work this way because an include path substitutes plain `{{.VAR}}`
references and evaluates nothing else there: no `{{if}}`, and no variable whose
value is itself a template. So `TASKLIB: '...//%s?ref={{.V | default "v2.2.0"}}'`
does not resolve — it reaches git as a literal ref and fails. The version is a
constant in the file, which is what pinning means anyway.

For the same reason the switch is an edit and not an argument: a `TASKLIB=`
on the command line or in the environment does not reach an include path,
which is resolved from the file's own `vars:` before either is read.

`task lint` is the whole gate, and it includes the behaviour tests in
`tests/<module>.test.sh`: each runs a module's tasks against shims for the tools
it calls and asserts on the exit status, the output and the argv the shims saw.
A fix to a module comes with a case there that fails without it.

`task surface` prints every module's tasks from this checkout, which is the one
view a consumer cannot get: `task --list-all` there shows what that repository
included, not what the library offers.

Only the YAML is fetched. Sibling scripts in this repo are **not** downloaded,
which is why every module is self-contained and expresses its logic in Task's
own primitives rather than shelling out to a helper.

A jq program too long to read on one line is written as functions in a `.jq`
file beside the module, and the module carries its text in a var behind a
`# jq-file:` marker — `k8s/images.jq` in `_K8S_IMAGES_JQ`. `task embed` copies
the file into the var, and `task lint` refuses the two apart, or a module that
has jq read a file.

#### Workflows are audited

`zizmor` runs over `.github/workflows/` in CI and in
the pre-commit hook, in its `auditor` persona. Actions are pinned to commit
SHAs with the version in a trailing comment, and Renovate moves the pins —
a tag is mutable, and a pin nobody updates is its own problem.

A step longer than one command runs a TypeScript command from `.github/ci/`
rather than carrying it in the YAML, so it is type-checked, unit-tested and
can be run on a laptop. Node runs the files as they are; the
`setup-ci` action pins Node and installs the locked dependencies. `task lint`
refuses a multi-line `run:` and a command no step runs.

#### How a module is written

Guards are `preconditions` (with an explanatory `msg`),
skips are `status`, cleanup is `defer`, iteration is `for`, and required
inputs are `requires`. Multi-line bash blocks were the previous
implementation; they are not the current one.

## Modules

### Languages and code

| Module | Namespace | What it covers |
|---|---|---|
| [`go/`](go/README.md) | `go` | build, test (+coverage, +integration, +tagged-compile), lint, fmt, tidy, vuln, bench, dep bumps — and the fmt, tidy and fix gates that rewrite nothing |
| [`node/`](node/README.md) | `node` | install, dev, build, lint, test, e2e, verify, generate, dep bumps |
| [`pnpm/`](pnpm/README.md) | `pnpm` | keep the corepack pnpm pin current and agreed across a repo's apps |
| [`python/*`](python/README.md) — poetry, uv | `python` | install/test/lint/format/typecheck/lock and dep bumps, one surface per manager |
| [`codegen/`](codegen/README.md) | `codegen` | mocks, protobuf stubs, `go generate`, sqlc — the drift gates for them, and buf lint, format and dep update |

### Scans

| Module | Namespace | What it covers |
|---|---|---|
| [`security/`](security/README.md) | `security` | gitleaks, trivy, govulncheck, golangci-lint, gosec, hadolint, buf breaking |
| [`checkov/`](checkov/README.md) | `checkov` | policy-scan manifests, charts, Dockerfiles and workflows |

### Release

| Module | Namespace | What it covers |
|---|---|---|
| [`release/`](release/README.md) | `release` | version derivation, image build/scan/push, chart lint/render/package/push, `deploy` |
| [`cosign/`](cosign/README.md) | `cosign` | sign the published image and chart, attest an SBOM, verify both |

### Kubernetes

| Module | Namespace | What it covers |
|---|---|---|
| [`k8s/`](k8s/README.md) | `k8s` | restart, logs, status, `helm upgrade --install`, port-forward, and waiting for a version to roll out |
| [`helm/`](helm/README.md) | `helm` | what is installed on a cluster, and removing it |
| [`argocd/`](argocd/README.md) | `argocd` | hard-refresh the apps a deploy republished, and operate the Argo server |
| [`sealed-secrets/`](sealed-secrets/README.md) | `sealed-secrets` | seal a value into a committable SealedSecret, fetch the controller key |

### Infrastructure

| Module | Namespace | What it covers |
|---|---|---|
| [`terraform/`](terraform/README.md) | `terraform` | the gates of a Terraform or OpenTofu configuration — format, validity, a lock file covering every platform, drift — and plan, apply and destroy through a saved plan |
| [`pulumi/`](pulumi/README.md) | `pulumi` | preview, update, refresh and destroy one Pulumi project, and read its outputs — the stack named on every call, the change shown before it is made |
| [`packer/`](packer/README.md) | `packer` | the gates of one Packer template — format, validity — and building it only once it is valid, with every name in `ONLY` and `EXCEPT` held to something the template has |
| [`nomad/`](nomad/README.md) | `nomad` | the gates of a directory of Nomad job files — format, validity — and submitting a job only as a plan that was saved, held to the modify index it was read at; stopping a job named whole |
| [`hcloud/`](hcloud/README.md) | `hcloud` | what a project owns in Hetzner Cloud, the power state of its servers, restarts at three levels of force, SSH and a VNC console |

### The repository itself

| Module | Namespace | What it covers |
|---|---|---|
| [`monorepo/`](monorepo/README.md) | `monorepo` | run one target across every component, registry preflight |
| [`github/`](github/README.md) | `github` | force-push a protected branch without leaving protection off |
| [`tasklib/`](tasklib/README.md) | `tasklib` | move every Taskfile's pin on this library and its lock together, and fail when they have come apart |

### Local development

| Module | Namespace | What it covers |
|---|---|---|
| [`compose/`](compose/README.md) | `compose` | local stack up/down/reset/logs |
| [`runtime/*`](runtime/README.md) — docker, orbstack, minikube, kind, k3d | `local` | run a locally built image on a local cluster, no registry |
| [`auth/`](auth/README.md) | `auth` | mint a local-dev JWT |

#### Local clusters

`release:image:build` writes to whatever Docker daemon the host talks to. Whether
that image is then visible to your cluster depends on the cluster: OrbStack and
Docker Desktop share the host's store and need nothing, minikube and kind and
k3d each have their own and need an import step. That difference is the only
thing the `runtime/*` modules contain, and they all expose the same three
tasks — `check`, `image:load`, `install` — so moving between them is one line:

```yaml
includes:
  local: { taskfile: '{{printf .TASKLIB "runtime/orbstack"}}', dir: . }
```

Include one alongside `release`, not instead of it: `local:image:load` moves
what `release:image:build` produced, and `local:install` helm-installs the
chart from disk against it with `pullPolicy=IfNotPresent`.

Each module is a directory holding a `Taskfile.yaml` and a `README.md` — the
table above links to them, and each one documents that module's inputs, its
tasks and a worked example. An include names the directory, so the layout inside
a module stays the module's own business.

`release` and `k8s` are two modules rather than one for the same reason a
publish-only CI job has no kubeconfig: neither half needs the other. Include
whichever the component actually does.

That split has to happen at *your* include, not inside a module. A module that
includes its own parts hands those parts the **library's** working directory
rather than yours — only the include you write carries `dir: .` — so every
relative path in them (`CHART_DIR`, `DOCKERFILE`, the info file) resolves in
the wrong tree. Each module's header documents its inputs. Run `task --list-all` in a consumer
to see the full surface.

## Conventions

### Variable scoping

A var declared in an included file *shadows* the
including file's value of the same name, and all included files share one
namespace. So no module here declares a bare knob name: every input is read
inline as `{{.NAME | default ...}}`, and every derived value carries its module's
prefix — `_REL_IMAGE`, `_GO_PKG`, `_CS_KEY`, `_RT_CTX`. Consumers own the plain
names, and two modules can never mean different things by the same one.

A few derived values cross a module boundary on purpose: `runtime/*` and
`cosign` read `_REL_VERSION` and `_REL_IMAGE` from `release`, and `cosign` reads
`_REL_DIGEST_FILE` — where `image:push` records the digest it pushed — because
they act on what a release published. They read them — they must never declare
them, or they would shadow the very values they are supposed to act on.

That is a contract between modules, so it is written down: `release` names the
values on an `# exports:` line in its header, and `task lint` refuses a read of
another module's var that is not exported there.

That namespace is the **repository's**, not the component's. A monorepo whose
root Taskfile includes several component Taskfiles puts all of their top-level
`vars:` into one pool: a name one component declares is what every other
component's includes read, and a module's own `default` never applies there.

```
a (declares DOCKERFILE: ./deploy/Dockerfile)  -> ./deploy/Dockerfile
b (declares nothing)                          -> ./deploy/Dockerfile  (not ./Dockerfile)
c (includes a different module entirely)      -> ./deploy/Dockerfile
```

Measured on Task 3.53.1, and again on 3.54.0 and 3.55.0. Worse, with two components
declaring different values and a third declaring none, which one wins is not
stable: repeated runs of one unchanged task return both answers.

So in a monorepo a module input goes in the `vars:` of the include that reads
it, where it is scoped to that component:

```yaml
includes:
  release:
    taskfile: '{{printf .TASKLIB "release"}}'
    dir: .
    vars:
      DOCKERFILE: ./deploy/Dockerfile
```

The quickstart above puts inputs at the top level because it shows one
repository with one component — a pool of one, which cannot collide.

Declaring the name in *every* component does not make it safe. Measured on
3.54.0, with two components declaring different values and a third include
beside them: the component that declares `name-a` reads `name-b` in one run
out of four. That is the label in a log line, and it is also the image and the
chart a `release:deploy` publishes under. `task monorepo:doctor` reports both
shapes — a name only some components declare, and a name several declare
with different values. The two ways out are the include's own `vars:`, as
above, and running each component as a child `task` process, which is what
`monorepo:each` does: a process of its own has a pool of its own.

### A monorepo runs its components, it does not include them

The one mistake this library cannot stop you making, and the costliest: a
root Taskfile that pulls each component's Taskfile in with `includes:`.

```yaml
# DO NOT: every component's top-level vars land in one pool
includes:
  api: { taskfile: ./backend/api, dir: ./backend/api }
  web: { taskfile: ./frontend/web, dir: ./frontend/web }
```

It looks right and mostly works. `task api:deploy` runs, each component
declares its own `PROJECT_NAME`, and nothing fails. But Task keeps a single
pool for the top-level `vars:` of everything a Taskfile includes, and which
component's value a module reads from it is not stable. Measured on 3.54.0,
`api` and `web` each declaring `PROJECT_NAME`, a third include beside them,
sixteen runs of one unchanged task:

| How the component gets its name | What `api`'s module read |
|---|---|
| top level of `vars:`, components included by the root | `api` 12 times, `web` 4 times |
| the `vars:` of the include that reads it | `api` 16 times |
| top level of `vars:`, component run as a child `task` process | `api` 16 times |

That is not a wrong label in a log. `PROJECT_NAME` is the image and the chart
`release:deploy` publishes under, `K8S_NAMESPACE` is where `k8s:restart`
rolls, `DOCKERFILE` is what gets built. One run in four, a component ships
under its sibling's name — and reports success.

**Run each component as a process of its own.** A process has a pool of its
own, so a component's Taskfile can stay exactly as the quickstart shows it.
For a fan-out — one target across every component — that is
[`monorepo:each`](monorepo/README.md). For `task api:<anything>` from the
root, a wildcard task per component:

```yaml
tasks:
  _component:
    internal: true
    dir: "{{.COMPONENT}}"
    requires: { vars: [COMPONENT, TARGET] }
    # What the root decides for every component goes through the
    # environment: a var on the call does not reach the child's own vars.
    env: { GLOBAL_REGISTRY: "{{.GLOBAL_REGISTRY}}" }
    cmd: task {{.TARGET | q}} -- {{.CLI_ARGS}}

  "api:*":
    desc: "Run a task in backend/api (task api:test)"
    cmds: [{ task: _component, vars: { COMPONENT: backend/api, TARGET: "{{index .MATCH 0}}" } }]
  "web:*":
    desc: "Run a task in frontend/web (task web:test)"
    cmds: [{ task: _component, vars: { COMPONENT: frontend/web, TARGET: "{{index .MATCH 0}}" } }]
```

`task api:test`, `task api:release:deploy` and `task api:test -- -run TestX`
all work as before, and so does a root task that calls `task: api:test`. What
changes: `task --list-all` at the root shows one `api:*` line instead of the
component's tasks — `task api:default`, or `task --list-all` in the
component, lists them — and a `vars:` block on a call to a component task no
longer arrives, so a value the root has to hand down goes through `env:` as
above, where the component reads it with `{{.NAME | default "…"}}`.

**Where a component has to be included** — the root needs its tasks inlined,
not just run — nothing a module reads may sit at the top level of the
component's `vars:`. It goes in the `vars:` of the include that reads it, as
[Variable scoping](#variable-scoping) shows, once per include. That protects
the modules and not the component's own tasks: one of those reading
`{{.PROJECT_NAME}}` from the top level is in the pool like everything else.

`task monorepo:doctor` reads a root Taskfile and names every var that can
reach one included component from another. A root with nothing to report is
one whose components cannot see each other.

### When a module's values are decided

A module's `vars:` are evaluated once,
as the include loads — not per call. Values reach them from the including
file's own vars, from the include's `vars:` block, and from the command line. A
`vars:` block on a `task:` reference does not reach them: it is visible to a
task's own `vars:` and nowhere else.

```yaml
# configures the module — the include carries the value
k8s: { taskfile: '{{printf .TASKLIB "k8s"}}', dir: ., vars: { CHART_DIR: deploy/orders } }

# does not — the module derived its chart directory when it loaded
- task: k8s:upgrade
  vars: { CHART_DIR: deploy/orders }
```

That is why a module here is scoped to one component. A repository that
needs the same module aimed at several targets includes it once per target,
rather than passing the target at the call.

Two modules read what they act on a second time, in each task's own `vars:`,
so that one include can serve several targets: [`pulumi`](pulumi/README.md#one-include-several-projects)
reads `PULUMI_DIR` and its `*_FLAGS`, and [`k8s`](k8s/README.md#one-include-several-deployments)
reads `PROJECT_NAME`, `K8S_NAMESPACE` and `K8S_DEPLOYMENT_NAME`. For those
inputs a value on the call that is not empty wins, then the include's, then
the default:

```yaml
# acts on orders — these three are read on the call
- task: k8s:restart
  vars: { K8S_NAMESPACE: orders }
```

Nothing else a module derives in its own top-level `vars:` follows a call:
`K8S_CONTEXT` and `CHART_DIR` in `k8s`, and what every other module derives
there, are decided as the include loads. An input a task reads where it uses
it — `ROLLOUT_TIMEOUT`, `TARGETS`, anything a task `requires` — has always
been the call's.

The `X: '{{.X | default "..."}}'` form in the quickstart is not decoration: a var
that reads a *different* name is fixed at whatever that name held, while one
that reads its own sees a value given on the command line. Write inputs that
way in a consumer and `task deploy REGISTRY=other` works.

The same order is why an input a module takes on the command line carries the
module's name — `PULUMI_STACK`, `NOMAD_JOB`, `HELM_CONFIRM`, `TASKLIB_VERSION`
— and not the short one. A top-level `STACK: prod` a consumer keeps for its
own tasks is read ahead of `STACK=dev` on the command line, by the module as
much as by the consumer, and the module would act on `prod` with nothing
saying so.

### Task naming

Public tasks are the plain verb for the work (`build`, `test`,
`deploy`, `restart`) namespaced by area when a module has several (`chart:push`,
`image:build`, `deps:update`).

A module's do-everything task is a verb too, not `all` — `security:scan`,
`cosign:sign`, `codegen:regenerate`. `all` names how much rather than what, in
the one place a consumer looks first, and it reads as a quantifier beside
siblings that are actions. Where the verb is taken by one of the steps, the
composite takes the area instead: `codegen:regenerate` sits beside the
`codegen:generate` step it runs.

Nor is a composite a selector. `scan select=<tool>` would need an enumerable
set of interchangeable items, and in these modules the items ARE the tasks:
each carries its own description and its own precondition naming the tool it
needs, and a selector hides both from `--list`. Variants are nested names here
— `test:coverage`, `fmt:check`, `deps:update` — and one convention for that is
the point. Internal helpers are `internal: true` and named
`_verb` when they stand alone, or `parent:_variant` when they are one branch of
a public task — the complementary `image:build:_do` / `image:build:_skipped`
pair, for instance, where exactly one of the two runs.

### A task you don't need

A module's task list is not all-or-nothing. Task's own `excludes:` on the
include drops specific tasks from it — not hidden from `--list-all`,
genuinely gone:

```yaml
includes:
  k8s:
    taskfile: '{{printf .TASKLIB "k8s"}}'
    dir: .
    excludes: ["port-forward"]
```

```console
$ task k8s:port-forward
task: Task "k8s:port-forward" does not exist
```

Real case: an infrastructure repository that only ever runs `k8s:restart`
and `k8s:status` has no service behind a Deployment to reach through
`port-forward`, and likely no use for tailing `logs` either — exclude both:

```yaml
excludes: ["port-forward", "logs"]
```

A group of tasks goes in one entry: `<prefix>:*` drops every task under that
prefix, so `excludes: ["server:*"]` on `argocd` leaves the application tasks
and takes away everything that touches the Argo server itself.

Name the task the way the module itself does — `port-forward`, not
`k8s:port-forward`. The namespaced form matches nothing, and `excludes`
fails silently: the task stays in the list, with no error saying why the
exclusion did not take.

Check what the task you are dropping is built on, too. `monorepo:deploy` is
defined in terms of `each`, so excluding `each` takes `deploy` down with it —
and the error names `each`, which is not the task anybody asked for:

```console
$ task ship:deploy
task: Task "ship:each" does not exist
```

### A value for one machine

From 3.55 Task reads a `Taskfile.override.yml` beside the root Taskfile and
lays it over that file: a local registry, a kube context, a task of your own,
without an edit anybody else has to see. It is local by design, so keep it
out of git:

```gitignore
[Tt]askfile.override.yml
[Tt]askfile.override.yaml
```

What it does to a module, measured on 3.55.0:

| In the override | What happens |
|---|---|
| a top-level var | it is the module's input, on every include — over the root's own `vars:` and over the `vars:` of the include |
| a task of the root's, by name | replaces it |
| a task of a module's, as `release:deploy` | no task loads at all: `Found multiple tasks (release:deploy)` |
| an include the root already has | refused: `can't redefine include` — so not the way to move a pin or change an include's `vars:` |
| an include the root does not have | added |

So an override reaches a module through its inputs, and only there. That is
enough to change what `release:deploy` publishes under, and Task does not say
the file was read — not under `--verbose` either. `task --list-all --json`
does: a task that came from it names it as its `location.taskfile`.

Three things here do not see it. `task -t Taskfile.yaml` loads that file and
nothing else, which is how `tasklib:check` and `tasklib:lock` load every
Taskfile. A module an override includes is therefore read by no Taskfile they
know: `check` calls its lock files left over and fails, and `lock` deletes
them.
`monorepo:doctor` reads the root Taskfile, so a component only the override
includes is not in its report. And only the root has one — `monorepo:each`
runs each component as a process of its own, which reads the override beside
*that* component's Taskfile, not the root's.

### An empty value turns nothing off

`{{.X | default "d"}}` yields `d` when `X`
is unset *and* when it is empty, so a consumer cannot switch a default off by
passing nothing:

```console
$ task show          # X unset → fallback
$ task show X=       # X empty → fallback, not ""
$ task show X=none   # → none
```

Every opt-out here is therefore an explicit value a consumer has to name —
`COSIGN_SIGN=0` makes the signing tasks no-ops, `E2E_SETUP=none` skips the
browser download. When adding one, pick a value and check for it; do not write
a default that an empty string is supposed to defeat, because it will not.

### Include naming

A module is included under its own directory name, because the include alias
is what names every task it brings in.

A **family** is the exception, and it is the point of being one. `runtime/*`
and `python/*` hold variants of a single surface — five local clusters, two
Python package managers — so they are included under the family name, `local`
and `python`, and swapping one variant for another is a single line with no
task rename anywhere in the consumer. `task lint` refuses a family whose
variants stop exposing the same tasks, which is what keeps that promise true;
a deliberate difference goes in `SURFACE_EXCEPT` with a reason.

### Logging

Component-scoped modules print `<marker> · <component> · <area> ·
<what happened>`; repo-scoped ones (`security`, `monorepo`, `argocd`) print
`<marker> · <module> · <what happened>`, because there is no one component to
name.

```
◉ start · core-api · image · build registry.example.com/acme/core-api:1.4.0
✔ ok    · core-api · image · pushed 1.4.0
○ skip  · core-api · chart · 1.4.0 already in the registry — skipping
▲ warn  · orders · cosign · commit cosign.pub, keep cosign.key out of the repo
✖ fail  · api · hcloud · poweron did not take on: api-1
```

A marker is a glyph and a word:

| Marker | Means | Colour |
| --- | --- | --- |
| `◉ start` | starting work | cyan |
| `✔ ok` | done | green |
| `○ skip` | nothing to do — skipped on purpose | grey |
| `▲ warn` | worth reading, but not fatal | yellow |
| `✖ fail` | failed | red |

The glyph and the word carry the meaning twice over, and the colour only
reinforces it: a line still reads in a log that has been stripped of ANSI,
and is found by a search for a plain word — `fail ·` — where a glyph is hard
to type. Each glyph is a single codepoint — no variation selector — and the
words are padded to one width, so every line's first field starts in the same
column in every terminal. Set `NO_COLOR` to any value to get the markers
without the escapes.

`·` separates the fields of a line and `→` marks a result, both from the same
vocabulary.

Each module defines its own markers, since one cannot import another's
variables; `task check:markers` holds the copies to one spelling.

A task that prints `◉ start` prints `✔ ok` when it succeeds, and
`task check:closed` refuses one that does not. A task that runs until it is
interrupted — a port-forward, a dev server — has no end to report and is let
through by its `interactive: true`; any other says why in a
`# start-only: <reason>` comment inside the task.

### Versioning

One scheme, in [`release/`](release/README.md):

```
exact tag, clean tree  →  X.Y.Z
otherwise, clean tree  →  <base>-dev.<committer-ts>.g<sha>
dirty tree             →  <base>-dev.<committer-ts>.dirty.<now>.g<sha>
```

`<base>` is the latest version tag one patch up, so a build after a release
sorts above it; `VERSION_BASE` sets it by hand. After a pre-release tag
`X.Y.Z-rc.N` a build is `X.Y.Z-rc.N.dev.…` instead, which sorts below the
release the candidate is for.

Committer timestamp rather than wall clock, so a clean tree produces the same
version on every run — that is what makes the publish path idempotent.
Timestamp before sha, so SemVer's left-to-right pre-release comparison orders
builds chronologically and ArgoCD's `>=0.0.0-0` resolver always picks the
newest push.

### Every tool invocation takes flags

A module wraps a tool; it does not own it. So every external command here
accepts a verbatim pass-through, named after the tool and ending in `_FLAGS`:

```yaml
sec:
  taskfile: '{{printf .TASKLIB "security"}}'
  dir: .
  vars: { TRIVY_FLAGS: '--severity HIGH,CRITICAL', GITLEAKS_FLAGS: '--log-opts=-n50' }
```

The value is spliced into the command unquoted, which is what makes several
flags in one string work — and what makes it the wrong place for a value that
came from outside the repository. These are for the person writing the
Taskfile, not for user input.

Where one module runs the same tool several ways, each call gets its own input
rather than one shared bag: `HELM_LINT_FLAGS`, `HELM_TEMPLATE_FLAGS`,
`HELM_PACKAGE_FLAGS` and `HELM_FLAGS` (registry calls) in `release`. A single
`HELM_FLAGS` would put `--dry-run` on a `helm package` that has no such flag.

### Secrets are marked

A value that is a credential — the JWT key in `auth`, the admin password in
`argocd`, the plaintext in `sealed-secrets` — is held in a var declared
`secret: true`. Task prints `*****` for such a var wherever it echoes a task:
under `--verbose`, `--dry` and `--summary`. The command still receives the
real value.

Two limits, both Task's. Only the var that is marked is masked, not a value
built from it, so a module marks the var its command reads. And a module
cannot mark a var it does not declare: the name *you* pass the value under —
`JWT_SECRET` in your own `vars:` — is yours to mark the same way, or
`--summary` in your repository still lists it.

### Commit the remote lock

A module pulled over the network — `?ref=vX.Y.Z` rather than a checkout beside
you — leaves a lock in `.task/remote/`:

```
.task/remote/git.github.com.go.<hash>.checksum
```

Task refuses to run when the content behind that ref no longer matches it:

```
task: Taskfile "...//go?ref=v14.6.0" not trusted by user
```

That is the only thing standing between a moved tag and your build, so commit
those `.checksum` files. It is also why this library asks for Task 3.54: 3.53.1
is the first release that checks an include's pinned `checksum:` when the file
comes from the cache, and 3.54.0 fixes poisoning of the remote git cache on a
host several users share. Most repositories ignore `.task/`, which throws the
lock away. Ignore what is *inside* it instead, then make the exception — git
re-includes nothing under a directory that is itself excluded, so `.task/`
followed by `!.task/remote/` still ignores the lock:

```gitignore
.task/*
!.task/remote/
```

`release:doctor` warns when the lock is ignored or not committed.

Each include leaves three files there, and they are not the same kind of thing:

| File | What it is | Commit it |
|---|---|---|
| `.checksum` | the hash of what the ref served when it was trusted | always — it is the lock |
| `.yaml` | the module itself, as fetched | to run without the network |
| `.timestamp` | when it was fetched | with the other two, or not at all — nothing reads it offline |

A checkout-based include produces no lock, because there is no fetch to
verify — nothing to commit until you move to a tag.

#### Moving the pin

The files are named by a hash of the include's whole URL, ref included. So a
new ref invalidates every one of them at once, in every directory that has a
Taskfile, and leaves the old ones behind. A pin moved without its lock fails
with `not trusted by user` — or, with no terminal to ask, the same error and
no prompt.

[`tasklib`](tasklib/README.md) does the whole move — every Taskfile's ref,
every lock, the stale files — and holds a repository to it afterwards:

```console
$ task tasklib:bump TASKLIB_VERSION=v15.0.0
$ task tasklib:check
```

It also ships the Renovate presets that find a pin in any Taskfile.

#### Run offline by default

Committed `.checksum` and `.yaml` files are everything Task needs, so a
repository that has them can stop fetching:

```yaml
# .taskrc.yml
remote:
  offline: true
```

The file is what Task reads, in the repository root and from every directory
below it. A `TASK_OFFLINE=1` in the environment is not: measured on 3.54.0
and again on 3.55.0, a run under it downloads every include as if it were not there. `--offline` on
the command line works, for one command.

This is the setup to prefer, and not only for speed. Online, every `task`
process clones each ref into one cache per user —
`~/Library/Caches/task` on macOS, `~/.cache/task` on Linux — and two that
start together collide there:

```
task: failed to clone repository
error: could not lock config file
```

Hook jobs running side by side do that, and so do two worktrees of one
repository, and so does a fan-out over a monorepo's components. Offline, none
of them touches the cache. The one command that has to go online says so
itself: `task --yes --offline=false --download tasklib:lock`.

#### In a git hook

A hook runs with `GIT_DIR` and `GIT_INDEX_FILE` set, and in a linked worktree
they point at the repository the hook fired in. A clone Task makes while they
are set writes into that repository's index. Offline there is no clone; a
hook that may go online clears them first:

```yaml
# lefthook.yml
run: env $(git rev-parse --local-env-vars | awk '{ print "-u " $0 }') task lint
```

### Idempotency

Re-running `task deploy` on an unchanged commit does nothing:
the image build is skipped when a clean tree's image is already in the local
store, and the chart push is skipped when that version is already in the
registry. A dirty tree always rebuilds — it is not reproducible by definition.

Everything runs under `silent: true`, so what you see is these lines plus
whatever the underlying tool prints.


## License

[MIT](LICENSE) — use it, copy a module into your own repository, change it,
ship it in something commercial. The one condition is that a copy carries the
copyright line and the permission notice with it.

---

Changing this library? See [CONTRIBUTING.md](CONTRIBUTING.md). Found a
vulnerability? See [SECURITY.md](SECURITY.md) rather than a public issue.
