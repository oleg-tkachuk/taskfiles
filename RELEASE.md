# Releasing

Trunk-based: `main` is the only long-lived branch, and a release is a tag.
There is no `develop` — consumers pin `?ref=vX.Y.Z`, so what is on `main`
cannot reach anyone who has not chosen it.

`main` is branch-protected: every change, including the maintainer's, lands
through a pull request, rebase-merged once the same checks CI runs pass. That
keeps the small-commit-per-change history direct pushes used to produce —
rebase replays each commit onto `main` rather than collapsing them — and it is
also what makes the GitHub release notes below mean something: they are built
from merged PRs.

## Cutting one

Fully automatic — there is no command to run. Once a PR merges to `main` and
every check passes, `ci.yml`'s `dispatch-release` job dispatches
[`release.yml`](.github/workflows/release.yml), which runs `semantic-release`
(config in [`.github/release/release.config.cjs`](.github/release/release.config.cjs)) against the commits
since the last tag. If any of them are release-worthy — see
[What a version number promises](#what-a-version-number-promises) — it
computes the next version, creates the tag and pushes it. If none are,
nothing happens: no tag, no error, just a run that says so.

`release.yml` then runs `ci.yml` for that tag with `-f tag=`, and its
`gate`, `consumable` and `publish` jobs pick it up from there. The tag push
cannot do that itself: a push made with `GITHUB_TOKEN` starts no workflow run.

## Publishing a tag that has no release

A tag can end up with no GitHub release — `semantic-release` pushed it and then
failed before handing it to `ci.yml`. Run the verification for that tag by
hand, from the tag itself:

```bash
gh workflow run ci.yml --ref vX.Y.Z -f tag=vX.Y.Z
```

`--ref` matters: every job checks out the tag, and a workflow taken from
`main` calls commands in `.github/ci/` that a tag older than them does not
have. Publishing an older tag after a newer one makes it `Latest`; move that
back with `gh release edit <newest tag> --latest`.

## What the workflow refuses

The run for a tag goes through the `gate`, `consumable` and `publish` jobs in
[`ci.yml`](.github/workflows/ci.yml), which `needs:` the same lint,
consumer-smoke and workflow-audit jobs an ordinary push runs — a tag whose own
CI is red never reaches `publish`. Past that, it will not publish a tag that:

- **`main` does not contain** — a tag cut on a side branch would ship a tree
  that CI on main never saw, to consumers who pinned it;
- **is not `vMAJOR.MINOR.PATCH`** — helm and OCI both reject a chart version
  that is not SemVer-2, and the modules mint chart versions from these tags.

It then includes the published tag **over the network**, the way a consumer
does. That is the only check that proves the tag is actually fetchable, and it
is why the workflow is slower than a lint.

## Notes live on GitHub, not in the repository

The GitHub release notes are generated from merged pull requests — see
[`.github/release.yml`](.github/release.yml) for how a PR's label sorts it
into a category. The `publish` job labels each PR from its commits before the
notes are written, the same commits the version number comes from: a `feat`
is a feature, a `fix` a bug fix, a `!` a breaking change. A label put on by
hand is kept.

A list of what merged does not say what a consumer has to do about it. That
is the **Consumer impact** section of the pull request's description, and the
notes open with it, under the pull request's title. Whoever writes the change
writes it there, once — a default that moved, a check that became stricter, a
tool now picked up from `PATH`. "None" leaves the pull request out.

There is no hand-written changelog to keep in sync with that:
[docs/changelog-to-5.4.0.md](docs/changelog-to-5.4.0.md) is a frozen
historical record through 5.4.0, the last version cut by hand before this
workflow existed, and CHANGELOG.md only points at it and at the releases page.

## What a version number promises

Renaming or removing a task is a major bump: these modules are a public API,
and `?ref=` is the only thing standing between a rename here and a consumer's
broken Taskfile. Adding a task or an input is a minor. A fix or a performance
change is a patch. Documentation, CI, refactors, tests and other internal
changes release nothing on their own — this is the plain
[Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/) preset
in `.github/release/release.config.cjs`, unmodified.

`semantic-release` reads that policy off the commits themselves, so a rename
or removal needs to be marked as such: `!` after the type, or a `BREAKING
CHANGE:` footer — see [Commit messages](CONTRIBUTING.md#commit-messages).
Conventional Commits has no type of its own for it.

## Deprecating instead of breaking

Every major makes every consumer move their `?ref=` and their remote lock by
hand, whichever module it was for — the library has one version. So a rename
does not take a major on its own. The old name keeps working for one major and
goes in the next:

- **A task:** the old name stays in the renamed task's `aliases:` — in every
  variant of a family, which `check:surface` holds them to. The rename is a
  `feat`; dropping the alias later is the breaking change.
- **An input:** the module reads the new name first and the old one after it,
  `{{.NEW | default .OLD | default "d"}}`, and its header and README list the
  old name as deprecated. The same two steps.
- **A value a consumer reads**, such as the info file `metadata` writes: a key
  is added, never renamed, and a consumer is told what to read instead of
  parsing a value's shape — `BUILD_KIND` rather than `-dev.` in a version.

Not everything can be bridged. A change of type — a string input that becomes
a list, read with `ref:` — has no form that accepts both, and a removal has
nothing to point at. Those stay breaking, and are worth collecting into one
major rather than spending one each.

`check:api` holds the surface to this: a task, alias or input present in the
latest release and missing now is refused unless `API_REMOVED` names it, with a
reason. That is the deliberate removal, and its commit carries the `!`.

## A default is part of the API

An input's default is what every consumer who never set it runs with — which,
for most inputs, is most consumers. Changing one changes their build on the
next bump, with no line in their Taskfile to point at.

So a default does not change in passing. `check:api` refuses one that differs
from the latest release unless `API_DEFAULTS_CHANGED` names the input, and the
pull request says what moved under **Consumer impact**. What version that
makes follows from what a consumer has to do:

- **Nothing** — the new default is one they would have chosen, and nothing of
  theirs can fail on it: a `feat` or a `fix`, as the change is.
- **Something** — a gate that now fails, a flag that is no longer passed, an
  input that now has to be set, a string that became a list: the commit
  carries the `!`, and it is worth holding for the next major with the others.

An input that gains a default where it had none asks nothing of anyone and is
not reported. Moving a literal into one of the module's own constants is not a
change either: the check reads through it.

---

Part of [taskfiles](README.md).
