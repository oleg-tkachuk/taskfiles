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
- [License](#license)

## Using it

```yaml
version: "3"
silent: true

vars:
  TASKLIB: 'https://github.com/oleg-tkachuk/taskfiles.git//%s?ref=v16.0.0'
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
[A monorepo runs its components](docs/conventions.md#a-monorepo-runs-its-components-it-does-not-include-them)
before writing the root.

The three names above `includes:` are inputs, not decoration. A module never
declares a bare input name — a var declared inside an included file *shadows*
the including file's value of the same name — so it reads
`{{.PROJECT_NAME | default "service"}}` instead, and the consumer sets the value
once at file level where every include sees it. Drop them and the image
becomes `localhost:5000/service` and `k8s:restart` rolls something in
`default`. See [Variable scoping](docs/conventions.md#variable-scoping).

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

The full rules, with the reasoning behind each, are in
[docs/conventions.md](docs/conventions.md). The ones a consumer meets first:

- [Variable scoping](docs/conventions.md#variable-scoping): set an input once
  at file level; a module never declares a bare input name, so it cannot
  shadow yours.
- [A monorepo runs its components, it does not include them](docs/conventions.md#a-monorepo-runs-its-components-it-does-not-include-them):
  included, one component reads another's `PROJECT_NAME`.
- [When a module's values are decided](docs/conventions.md#when-a-modules-values-are-decided):
  a module's vars are evaluated once, as the include loads, so `vars:` on a
  `task:` call does not reach them.
- [Task naming](docs/conventions.md#task-naming) and
  [Include naming](docs/conventions.md#include-naming): plain verbs, and each
  module included under its own directory name (a family under the family's).
- [A task you don't need](docs/conventions.md#a-task-you-dont-need): trim a
  module with `excludes:`.
- [A value for one machine](docs/conventions.md#a-value-for-one-machine):
  `Taskfile.override.yml`, never committed.
- [An empty value turns nothing off](docs/conventions.md#an-empty-value-turns-nothing-off):
  `X=` falls back to the default; it does not switch it off.
- [Logging](docs/conventions.md#logging),
  [Versioning](docs/conventions.md#versioning),
  [Every tool invocation takes flags](docs/conventions.md#every-tool-invocation-takes-flags),
  [Secrets are marked](docs/conventions.md#secrets-are-marked) and
  [Idempotency](docs/conventions.md#idempotency): how every module behaves.
- [Commit the remote lock](docs/conventions.md#commit-the-remote-lock): commit
  `.task/remote` checksums, move the pin with `tasklib:lock`, and run offline
  by default.

## License

[MIT](LICENSE) — use it, copy a module into your own repository, change it,
ship it in something commercial. The one condition is that a copy carries the
copyright line and the permission notice with it.

---

Changing this library? See [CONTRIBUTING.md](CONTRIBUTING.md). Found a
vulnerability? See [SECURITY.md](SECURITY.md) rather than a public issue.
