#!/usr/bin/env bash
# cosign: the SBOM attestation is typed after the format syft wrote, and a
# missing signing config is refused before cosign is called.
source "$(dirname "$0")/lib.sh"

shim syft 'exit 0'
# generate-key-pair writes into the working directory, as cosign does.
# verify fails for a ref UNSIGNED names, public-key prints the half of the key
# it is given.
# shellcheck disable=SC2016 # the shim's own variables, written literally
shim cosign 'case "$1" in
  generate-key-pair) : > cosign.key; : > cosign.pub ;;
  verify) for ref in "$@"; do :; done; [ "$ref" != "${UNSIGNED-}" ] ;;
  public-key) printf "public half of %s\n" "$3" ;;
esac'

# cosign acts on what release published, so the consumer includes both.
cat > "$CONSUMER/Taskfile.yaml" <<YAML
version: "3"
silent: true
vars:
  PROJECT_NAME: app
  APP_VERSION: 1.2.3
includes:
  release: { taskfile: '$LIB_ROOT/release', dir: . }
  cosign: { taskfile: '$LIB_ROOT/cosign', dir: . }
YAML
mkdir -p "$CONSUMER/deploy/sigstore"
touch "$CONSUMER/deploy/sigstore/cosign.key" "$CONSUMER/deploy/sigstore/signing-config.json"

# The digest release:image:push recorded for this version — what the image is
# signed, attested and verified by.
readonly DIGEST=sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
digest_file="$CONSUMER/.task/release/1.2.3.digest"
record() { mkdir -p "$(dirname "$digest_file")"; printf '%s\n' "$1@$DIGEST" > "$digest_file"; }
record localhost:5000/app
# And the one release:chart:push recorded for the chart.
readonly CHART_DIGEST=sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
chart_digest_file="$CONSUMER/.task/release/1.2.3.chart.digest"
record_chart() { printf '%s\n' "$1@$CHART_DIGEST" > "$chart_digest_file"; }
record_chart localhost:5000/charts/app

run_task cosign:sbom
expect_status ok "sbom: attests with the default format"
expect_call "-o spdx-json=" "sbom: syft writes spdx-json by default"
expect_call "--type spdxjson" "sbom: an spdx-json SBOM is attested as spdxjson"

reset_calls
run_task cosign:sbom SBOM_FORMAT=cyclonedx-json
expect_status ok "sbom: attests a CycloneDX SBOM"
expect_call "--type cyclonedx" "sbom: a cyclonedx-json SBOM is attested as cyclonedx"
refute_call "--type spdxjson" "sbom: a cyclonedx-json SBOM is not labelled SPDX"

reset_calls
run_task cosign:sbom SBOM_FORMAT=spdx-json@2.2
expect_status ok "sbom: a versioned format is accepted"
expect_call "--type spdxjson" "sbom: a versioned spdx-json is attested as spdxjson"

reset_calls
run_task cosign:sbom SBOM_FORMAT=syft-table
expect_status fail "sbom: a format cosign has no predicate type for is refused"
refute_call "cosign attest" "sbom: nothing is attested under the wrong type"

# A value is data wherever it reaches a shell: none of these runs, and each
# reaches cosign or syft whole. ${IFS} keeps the ref one word for verify's split.
pwned="$WORK/pwned"
evil="\$(touch\${IFS}$pwned)"
key="deploy/sigstore/k$evil.key"
mkdir -p "$(dirname "$CONSUMER/$key")"
touch "$CONSUMER/$key"

# Set in the consumer's own vars, which reach every module.
cp "$CONSUMER/Taskfile.yaml" "$WORK/Taskfile.plain"
# name_line <awk program> — the consumer's Taskfile, rewritten around the line
# that names the project. NEW is what the program prints there.
name_line() {
  awk "$1" "$WORK/Taskfile.plain" > "$CONSUMER/Taskfile.yaml"
}
NEW="  PROJECT_NAME: 'app$evil'" name_line '$0 == "  PROJECT_NAME: app" { print ENVIRON["NEW"]; next } { print }'
reset_calls
record "localhost:5000/app$evil"
record_chart "localhost:5000/charts/app$evil"
run_task cosign:sign "COSIGN_KEY=$key"
cp "$WORK/Taskfile.plain" "$CONSUMER/Taskfile.yaml"
expect_status ok "values: sign runs with a \$( ) in the name and key"
if [ -e "$pwned" ]; then fail "values: a \$( ) in the name or key ran during sign"; else pass "values: a \$( ) in the name or key does not run during sign"; fi
expect_call "cosign sign --yes --signing-config deploy/sigstore/signing-config.json --key $key localhost:5000/app$evil@$DIGEST" "values: the image is signed by digest with the key and ref as data"
expect_call "cosign sign --yes --signing-config deploy/sigstore/signing-config.json --key $key localhost:5000/charts/app$evil@$CHART_DIGEST" "values: the chart is signed by digest with the key and ref as data"
expect_call "syft localhost:5000/app$evil@$DIGEST -q -o spdx-json=" "values: syft reads the ref as data"
expect_call "--type spdxjson localhost:5000/app$evil@$DIGEST" "values: the SBOM is attested to the ref as data"
expect_output "app$evil · cosign · signed localhost:5000/app$evil@$DIGEST" "values: the log line prints the name and ref as data"

touch "$CONSUMER/deploy/sigstore/cosign.pub"
NEW="  IMAGE_NAMESPACE: 'ns$evil'" name_line '{ print } $0 == "  PROJECT_NAME: app" { print ENVIRON["NEW"] }'
reset_calls
record "localhost:5000/ns$evil/app"
record_chart "localhost:5000/ns$evil/charts/app"
run_task cosign:verify
cp "$WORK/Taskfile.plain" "$CONSUMER/Taskfile.yaml"
expect_status ok "values: verify runs with a \$( ) in the namespace"
if [ -e "$pwned" ]; then fail "values: a \$( ) in the namespace ran during verify"; else pass "values: a \$( ) in the namespace does not run during verify"; fi
expect_call "cosign verify --insecure-ignore-tlog=true --key deploy/sigstore/cosign.pub localhost:5000/ns$evil/app@$DIGEST" "values: the image digest reaches verify as data"
expect_call "cosign verify --insecure-ignore-tlog=true --key deploy/sigstore/cosign.pub localhost:5000/ns$evil/charts/app@$CHART_DIGEST" "values: the chart digest reaches verify as data"

reset_calls
run_task cosign:keygen "COSIGN_DIR=keys$evil"
expect_status ok "values: keygen runs with a \$( ) in the key directory"
if [ -e "$pwned" ]; then fail "values: a \$( ) in the key directory ran during keygen"; else pass "values: a \$( ) in the key directory does not run during keygen"; fi
if [ -d "$CONSUMER/keys$evil" ]; then pass "values: the key directory is created under its literal name"; else fail "values: no directory named keys$evil"; fi
expect_call "cosign generate-key-pair" "values: keygen generates the key pair"
expect_call "--no-default-oidc --out keys$evil/signing-config.json" "values: the signing config path reaches cosign as data"

rm -f "$CONSUMER/deploy/sigstore/signing-config.json"
reset_calls
run_task cosign:image
expect_status fail "image: a missing signing config is refused"
expect_output "signing-config.json not found" "image: names the missing signing config"
refute_call "cosign sign" "image: cosign is not called without its signing config"

# No recorded digest is refused, not signed by tag: a tag can be moved between
# the push and the signature, which is the gap signing by digest closes.
touch "$CONSUMER/deploy/sigstore/signing-config.json"
rm -f "$digest_file"
for t in image sbom verify; do
  reset_calls
  run_task "cosign:$t"
  expect_status fail "$t: no recorded digest is refused"
  expect_output ".task/release/1.2.3.digest not found" "$t: names the digest file and what writes it"
  refute_call "cosign " "$t: cosign is not called without a digest"
done

# A chart version published from another tree has no digest here. Signed then,
# it is done; unsigned, this tree cannot vouch for it.
rm -f "$chart_digest_file"
reset_calls
run_task cosign:chart
expect_status ok "chart: one signed when it was published passes without a digest"
expect_call "cosign verify --insecure-ignore-tlog=true --key deploy/sigstore/cosign.pub localhost:5000/charts/app:1.2.3" "chart: its signature is checked"
refute_call "cosign sign" "chart: it is not signed again by its tag"
reset_calls
UNSIGNED=localhost:5000/charts/app:1.2.3 run_task cosign:chart
expect_status fail "chart: an unsigned one without a digest is refused"
expect_output ".task/release/1.2.3.chart.digest not found" "chart: names the digest file and what writes it"
refute_call "cosign sign" "chart: nothing is signed by a tag"
record_chart localhost:5000/charts/app
reset_calls
run_task cosign:chart
expect_status ok "chart: signs the digest that was pushed"
expect_call "localhost:5000/charts/app@$CHART_DIGEST" "chart: by digest"
refute_call "app:1.2.3" "chart: and not by its tag"
record localhost:5000/app

# COSIGN_SIGN=0 turns every task off, verify included.
reset_calls
run_task cosign:sign COSIGN_SIGN=0
expect_status ok "off: sign passes with signing off"
refute_call "cosign " "off: sign calls no cosign"
run_task cosign:verify COSIGN_SIGN=0
expect_status ok "off: verify passes with signing off"
refute_call "cosign " "off: verify calls no cosign"

# check compares the key with the public half that was committed.
reset_calls
printf 'public half of deploy/sigstore/cosign.key\n' > "$CONSUMER/deploy/sigstore/cosign.pub"
run_task cosign:check
expect_status ok "check: the key of COSIGN_PUB passes"
printf 'public half of another key\n' > "$CONSUMER/deploy/sigstore/cosign.pub"
run_task cosign:check
expect_status fail "check: another key is refused"
expect_output "deploy/sigstore/cosign.key is not the private half of deploy/sigstore/cosign.pub" "check: names both"
run_task cosign:check COSIGN_KEY=missing.key
expect_status fail "check: a missing key is refused"
expect_output "missing.key not found" "check: names the missing key"
reset_calls
run_task cosign:check COSIGN_SIGN=0
expect_status ok "check: passes with signing off"
refute_call "cosign " "check: calls no cosign with signing off"

# verify:ref takes any artifact, by digest and nothing else.
other="registry.example.com:5000/acme/other@$DIGEST"
reset_calls
run_task cosign:verify:ref "REF=$other"
expect_status ok "verify:ref: a signed artifact passes"
expect_call "cosign verify --insecure-ignore-tlog=true --key deploy/sigstore/cosign.pub $other" "verify:ref: asks about that artifact"
UNSIGNED=$other run_task cosign:verify:ref "REF=$other"
expect_status fail "verify:ref: an unsigned artifact is refused"
expect_output "unsigned or bad signature: $other" "verify:ref: names it"
for ref in acme/other:1.2.3 "acme/other@sha256:abc" "acme/other@${DIGEST}a" "@$DIGEST" "acme/other@$DIGEST x"; do
  reset_calls
  run_task cosign:verify:ref "REF=$ref"
  expect_status fail "verify:ref: '$ref' is refused"
  refute_call "cosign " "verify:ref: cosign is not asked about '$ref'"
done
rm -f "$pwned"
run_task cosign:verify:ref "REF=acme/other$evil@$DIGEST"
expect_status ok "verify:ref: a \$( ) in REF is data"
if [ -e "$pwned" ]; then fail "verify:ref: a \$( ) in REF ran"; else pass "verify:ref: a \$( ) in REF does not run"; fi

# A key in a KMS is an address: no file to look for, and none to generate.
for key in awskms:///alias/release hashivault://release pkcs11:token=release; do
  reset_calls
  run_task cosign:image "COSIGN_KEY=$key"
  expect_status ok "kms: signs with $key"
  expect_call "--key $key localhost:5000/app@$DIGEST" "kms: $key reaches cosign as it is"
  reset_calls
  run_task cosign:keygen "COSIGN_KEY=$key"
  expect_status fail "kms: keygen makes no key for $key"
  expect_output "is an address, not a file" "kms: keygen says why"
  refute_call "generate-key-pair" "kms: nothing is generated for $key"
done

# keygen writes the pair where COSIGN_KEY and COSIGN_PUB say — the paths sign
# and verify read — and the guard checks those same paths.
reset_calls
run_task cosign:keygen COSIGN_DIR=kd COSIGN_KEY=secret/release.key COSIGN_PUB=public/release.pub
expect_status ok "keygen: generates a pair at custom paths"
if [ -f "$CONSUMER/secret/release.key" ] && [ -f "$CONSUMER/public/release.pub" ]; then
  pass "keygen: the key and public key land at COSIGN_KEY and COSIGN_PUB"
else
  fail "keygen: the key and public key land at COSIGN_KEY and COSIGN_PUB"
fi
if [ -e "$CONSUMER/kd/cosign.key" ]; then fail "keygen: a second key was left in COSIGN_DIR"; else pass "keygen: no second key is left in COSIGN_DIR"; fi
reset_calls
run_task cosign:keygen COSIGN_DIR=kd COSIGN_KEY=secret/release.key COSIGN_PUB=public/release.pub
expect_status ok "keygen: a second run passes"
refute_call "generate-key-pair" "keygen: an existing key at COSIGN_KEY is never regenerated"

# A public key without its private key is someone's published identity:
# generating over it would orphan every signature made under it.
rm -f "$CONSUMER/secret/release.key"
reset_calls
run_task cosign:keygen COSIGN_DIR=kd COSIGN_KEY=secret/release.key COSIGN_PUB=public/release.pub
expect_status fail "keygen: a public key with no private key is refused"
refute_call "generate-key-pair" "keygen: the existing public key is not overwritten"


# Task merges the includes in an order that changes from run to run, so a value
# read from release is computed with cosign's inputs in some runs and without
# them in others. Each way of naming the version is run often enough to see both.
readonly RUNS=12
both_includes() {
  cat > "$CONSUMER/Taskfile.yaml" <<YAML
version: "3"
silent: true
includes:
  release: { taskfile: '$LIB_ROOT/release', dir: ., vars: $1 }
  cosign: { taskfile: '$LIB_ROOT/cosign', dir: ., vars: $1 }
YAML
}
# signs_every_run <what it shows> <ref signed> <task args...>
signs_every_run() {
  what=$1 ref=$2 missed=0
  shift 2
  for _ in $(seq "$RUNS"); do
    reset_calls
    run_task cosign:image "$@"
    grep -qF -- "$ref" "$CALLS" || missed=$((missed + 1))
  done
  if [ "$missed" = 0 ]; then pass "$what"; else fail "$what ($missed of $RUNS runs did not)"; fi
}
printf '%s\n' "localhost:5000/app@$DIGEST" > "$CONSUMER/.task/release/7.8.9.digest"
both_includes '{ PROJECT_NAME: app }'
signs_every_run "version: APP_VERSION on the command line names what is signed" "localhost:5000/app@$DIGEST" APP_VERSION=7.8.9
both_includes '{ PROJECT_NAME: app, APP_VERSION: 7.8.9 }'
signs_every_run "version: APP_VERSION in both includes names what is signed" "localhost:5000/app@$DIGEST"
finish
