#!/usr/bin/env bash
# Report a Renovate setup that has broken without saying so.
#
# Every failure here is silent in Renovate itself: a pin its regex no longer
# matches gets no pull request, for ever; a post-upgrade command missing from
# the allow-list is skipped with a log warning; a root renovate.json shadows
# .github/renovate.json entirely. None of them turns anything red.
#
# Usage: check-renovate.sh [repository root]   (exit 1 on a finding)
set -euo pipefail

command -v yq >/dev/null || { printf '%s\n' "yq is not installed — https://github.com/mikefarah/yq#install" >&2; exit 2; }

root=${1:-.}
cd "$root"

CONFIG=.github/renovate.json
WORKFLOW=.github/workflows/renovate.yml
RELEASE_NOTES=.github/release.yml
# Renovate reads the root file before .github/, and a stale one wins.
SHADOW=renovate.json
ANNOTATION='# renovate:'
# The job-level condition that keeps an issue event from anyone but the
# dashboard's real author from starting a run holding the token.
AUTHOR_CHECK='github.event.issue.user.login == github.repository_owner'
# Renovate's exitCodeForErrors: without it a repository-changed or other
# abandoned run exits 0.
EXIT_CODE_VAR=RENOVATE_EXIT_CODE_FOR_ERRORS
# A pin no built-in manager sees: a *_VERSION key, or a `uvx tool@x`.
PIN_RE='^[[:space:]]*[A-Z0-9_]+_VERSION:[[:space:]]*[0-9]|uvx [^[:space:]]+@'

found=0
report() { printf '%s\n' "$*"; found=1; }

[ -e "$SHADOW" ] && report "$SHADOW: shadows $CONFIG — Renovate reads it first and ignores the other"

json() { yq -p json -o tsv "$1" "$CONFIG"; }

# ─── every annotated pin is matched, and every pin is annotated ─────────────
# A manager that names its datasource in a template rather than in a
# `# renovate:` comment reads pins that carry no annotation; it is checked in
# the next section instead.
ANNOTATED='.customManagers[] | select(has("datasourceTemplate") | not)'
TEMPLATED='.customManagers[] | select(has("datasourceTemplate"))'

files=$(git ls-files 2>/dev/null || find . -type f | awk '{ sub(/^\.\//, ""); print }')

# One per line; no mapfile, which macOS's bash 3.2 does not have.
patterns=$(json "$ANNOTATED | .managerFilePatterns[] | sub(\"^/\"; \"\") | sub(\"/\$\"; \"\")")
regexes=$(json "$ANNOTATED | .matchStrings[]")

# matches <pattern list> <file>: does any pattern in the list match the path?
matches() {
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if FILE=$2 RE=$p perl -e 'exit($ENV{FILE} =~ /$ENV{RE}/ ? 0 : 1)'; then return 0; fi
  done <<< "$1"
  return 1
}

# count <regex list> <file>: how many times the expressions match the file.
count() {
  total=0
  while IFS= read -r re; do
    [ -n "$re" ] || continue
    n=$(RE=$re perl -0777 -ne 'my $n = 0; $n++ while /$ENV{RE}/g; print $n' "$2")
    total=$((total + n))
  done <<< "$1"
  printf '%s\n' "$total"
}

# The patterns and expressions below are Renovate's own, written for a regex
# engine with named groups and lazy quantifiers. awk has neither, so they are
# matched with perl; everything else here reads text with awk.
for file in $files; do
  matches "$patterns" "$file" || continue

  annotated=$(ANN=$ANNOTATION awk 'index($0, ENVIRON["ANN"]) { n++ } END { print n + 0 }' "$file")
  matched=$(count "$regexes" "$file")
  [ "$matched" = "$annotated" ] || report "$file: $annotated annotated pin(s), $matched matched by $CONFIG's customManagers"

  bare=$(PIN_RE=$PIN_RE ANN=$ANNOTATION F=$file awk '
    $0 ~ ENVIRON["PIN_RE"] && index(prev, ENVIRON["ANN"]) == 0 { printf "%s:%d: a pin with no `%s` comment above it\n", ENVIRON["F"], NR, ENVIRON["ANN"] }
    { prev = $0 }' "$file")
  [ -z "$bare" ] || report "$bare"
done

# ─── every templated manager still finds its pins ───────────────────────────
# No annotation to count against, so the floor is one: a file the manager is
# pointed at that its expressions no longer match is a pin left behind, and a
# manager pointed at no file at all has lost its pattern.
n_templated=$(json "[$TEMPLATED] | length")
i=0
while [ "$i" -lt "$n_templated" ]; do
  tpatterns=$(json "[$TEMPLATED][$i] | .managerFilePatterns[] | sub(\"^/\"; \"\") | sub(\"/\$\"; \"\")")
  tregexes=$(json "[$TEMPLATED][$i] | .matchStrings[]")
  tname=$(json "[$TEMPLATED][$i] | .description // \"customManagers (templated) #$i\"" | cut -c1-60)
  seen=0
  for file in $files; do
    matches "$tpatterns" "$file" || continue
    seen=1
    [ "$(count "$tregexes" "$file")" -gt 0 ] || report "$file: no pin matched by $CONFIG's customManager \"$tname…\""
  done
  [ "$seen" = 1 ] || report "$CONFIG: customManager \"$tname…\" matches no file in the repository"
  i=$((i + 1))
done

# ─── every post-upgrade command is allowed ──────────────────────────────────
allowed=$(yq '.jobs[].steps[] | select(.uses // "" | test("^renovatebot/github-action@")) | .env.RENOVATE_ALLOWED_COMMANDS // "[]"' "$WORKFLOW")
allow=$(printf '%s' "$allowed" | yq -p json -o tsv '.[]')
while IFS= read -r cmd; do
  [ -n "$cmd" ] || continue
  ok=false
  while IFS= read -r re; do
    [ -n "$re" ] || continue
    if CMD=$cmd RE=$re perl -e 'exit($ENV{CMD} =~ /$ENV{RE}/ ? 0 : 1)'; then ok=true; break; fi
  done <<< "$allow"
  [ "$ok" = true ] || report "$CONFIG: postUpgradeTasks command '$cmd' matches nothing in $WORKFLOW's RENOVATE_ALLOWED_COMMANDS"
done < <(json '.. | select(tag == "!!map" and has("postUpgradeTasks")) | .postUpgradeTasks.commands[]')

# ─── an issue event still has to come from the dashboard's author ───────────
yq '.jobs[].if // ""' "$WORKFLOW" | WANT=$AUTHOR_CHECK awk 'index($0, ENVIRON["WANT"]) { found = 1 } END { exit !found }' \
  || report "$WORKFLOW: no job checks '$AUTHOR_CHECK' — any issue titled Dependency Dashboard could start a run"

# ─── a run that abandons the repository still fails the job ─────────────────
exit_code=$(yq ".jobs[].steps[] | select(.uses // \"\" | test(\"^renovatebot/github-action@\")) | .env.$EXIT_CODE_VAR // \"\"" "$WORKFLOW")
[ "$exit_code" = true ] \
  || report "$WORKFLOW: $EXIT_CODE_VAR is not 'true' — an aborted run would exit 0 and leave the workflow green"

# ─── Renovate's labels keep its pull requests out of the release notes ──────
excluded=$(yq '.changelog.exclude.labels[]' "$RELEASE_NOTES")
while IFS= read -r label; do
  [ -n "$label" ] || continue
  WANT=$label awk '$0 == ENVIRON["WANT"] { found = 1 } END { exit !found }' <<< "$excluded" || report "$RELEASE_NOTES: label '$label' from $CONFIG is not excluded from the release notes"
done < <(json '.labels[]')

exit "$found"
