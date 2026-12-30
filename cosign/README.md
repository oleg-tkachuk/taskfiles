# cosign — signing and SBOMs

Signs what `release` published and attests what is inside it. Include it
alongside `release` and chain it after — the release publishes, this signs.

```yaml
includes:
  cosign: { taskfile: '{{printf .TASKLIB "cosign"}}', dir: . }
```

`dir: .` is required: it pins the module's commands to the including
component's directory. The namespace above is the convention used across this
workspace — tasks then read `cosign:<task>`.

## Tasks

| Task | What it does |
|---|---|
| `sign` | Sign the image and the chart, then attest the image's SBOM |
| `chart` | Sign the published chart by the digest `release:chart:push` recorded |
| `check` | Fail unless `COSIGN_KEY` is the private half of `COSIGN_PUB` |
| `image` | Sign the published image by the digest `release:image:push` recorded |
| `keygen` | One-time — generate the cosign key pair and a no-transparency-log signing config |
| `sbom` | Generate an SBOM for the published image and attest it to that digest |
| `verify` | Verify the signatures on the published image and chart, by digest |
| `verify:ref` | Verify the signature on any artifact by its digest: `REF=<repository>@sha256:…` |

## Inputs

| Var | Default | Meaning |
|---|---|---|
| `COSIGN_DIR` | `deploy/sigstore` | where the key pair lives |
| `COSIGN_KEY` | `<dir>/cosign.key` | private key: a file, never committed, or a [KMS address](#a-key-in-a-kms) |
| `COSIGN_PUB` | `<dir>/cosign.pub` | public key; commit this one |
| `COSIGN_SIGNING_CONFIG` | `<dir>/signing-config.json` | written by `keygen`; keeps signing off the public infrastructure. Required by `sign` and `sbom` |
| `COSIGN_SIGN` | `1` | `0` makes every task here a no-op |
| `COSIGN_SIGN_FLAGS` | — | extra flags for sign and attest |
| `COSIGN_VERIFY_FLAGS` | `--insecure-ignore-tlog=true` | the default matches signing without a transparency log |
| `SBOM_FORMAT` | `spdx-json` | syft output format, `spdx-json` or `cyclonedx-json`; the attestation's predicate type follows it |
| `SYFT_FLAGS` | — | verbatim extra syft flags |
| `SBOM_INSECURE` | `0` | `1` when the registry's certificate is one syft rejects |

Plus `PROJECT_NAME`, `REGISTRY`, `GLOBAL_REGISTRY`, `IMAGE_NAMESPACE` and
`CHART_NAME`, read the same way `release` reads them.

## By digest, not by tag

The image is signed, attested and verified as `<image>@sha256:…`, the digest
`release:image:push` recorded in `.task/release/<version>.digest`, and the chart
as the digest `release:chart:push` recorded in
`.task/release/<version>.chart.digest`. A tag can be moved between the push and
the signature, and the signature then vouches for whatever it points at.

So `image`, `sbom` and `verify` run in the tree that pushed, after the push. A
job that signs somewhere else has no digest file and is refused, by name,
rather than signed by tag.

`release:chart:push` skips a version that is already published, so a deploy
repeated from another tree has no digest of the chart. `chart` then passes if
that chart carries this key's signature, and is refused if it does not.

`verify:ref` asks about any other artifact, such as the version a rollback goes
back to. It takes a digest only.

## Before a build

`check` compares `COSIGN_KEY` with the committed `COSIGN_PUB`. A machine that
holds another key signs without a word, and whoever verifies with `COSIGN_PUB`
refuses the result, so ask first:

```yaml
tasks:
  deploy:
    cmds:
      - task: cosign:check
      - task: release:deploy
      - task: cosign:sign
```

## A key in a KMS

`COSIGN_KEY` may be an address cosign knows, such as `awskms://…`, `gcpkms://…`,
`azurekms://…`, `hashivault://…`, `k8s://…` or `pkcs11:…`. There is no file to
look for then, and `keygen` refuses it: create the key in the KMS, and commit
what `cosign public-key --key <address>` prints as `COSIGN_PUB`.

## Examples

```yaml
includes:
  release: { taskfile: '{{printf .TASKLIB "release"}}', dir: . }
  cosign:    { taskfile: '{{printf .TASKLIB "cosign"}}', dir: . }

tasks:
  deploy:
    cmds:
      - task: release:deploy
      - task: cosign:sign         # image + chart + SBOM attestation
```

```console
$ task cosign:keygen              # once, then commit cosign.pub only
✔ ok    · orders · cosign · wrote deploy/sigstore/cosign.key, deploy/sigstore/cosign.pub and deploy/sigstore/signing-config.json
▲ warn  · orders · cosign · commit cosign.pub, keep cosign.key out of the repo

$ task deploy
✔ ok    · orders · cosign · signed registry.example.com/acme/orders@sha256:…
✔ ok    · orders · cosign · signed registry.example.com/acme/charts/orders@sha256:…
✔ ok    · orders · cosign · SBOM attested to registry.example.com/acme/orders@sha256:…

$ task cosign:verify
✔ ok    · orders · cosign · verified registry.example.com/acme/orders@sha256:…
✔ ok    · orders · cosign · verified registry.example.com/acme/charts/orders@sha256:…
```

Publishing unsigned on purpose, for one run:

```console
$ task deploy COSIGN_SIGN=0
```

## Missing tools are an error, not a skip

An artifact that is quietly unsigned is the whole failure mode this module exists
to prevent. A missing key or a missing syft fails with the command that fixes it;
turning signing off is something you say out loud, with `COSIGN_SIGN=0`.

## No transparency log by default

`keygen` writes a signing config with no Rekor, Fulcio, TSA or OIDC, because a
private registry cannot verify against the public log anyway. Publishing to a
public registry instead? Point `COSIGN_SIGNING_CONFIG` at a signing config that
names the public services, and take `--insecure-ignore-tlog=true` back out of
`COSIGN_VERIFY_FLAGS`. Signing always uses `COSIGN_KEY`; keyless signing is not
something this module does.

## keygen refuses to overwrite

A regenerated key silently invalidates every signature already published under
the old one. Rotation is deliberate: move the old key aside yourself.

---

Part of [taskfiles](../README.md).
