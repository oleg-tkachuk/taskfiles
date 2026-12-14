#!/usr/bin/env bash
# Run shellcheck over every command a module's tasks run.
#
# Most of this library's shell lives in `cmds:`, not in scripts/, and nothing
# else lints it. Each command is checked on its own, as Task runs it: one
# command is one shell, so a variable set in one is not set in the next.
#
# A command is a Go template before it is shell. Every `{{...}}` becomes the
# word __T__ before shellcheck reads it, which is close enough for what the
# gate is for: a syntax error, a test that is always true, a misused builtin.
# What the substitution itself makes shellcheck report is excluded below, each
# with the reason; severity is warning and above, as for scripts/.
#
# Usage: check-shell.sh <Taskfile>...   (exit 1 on a finding, 2 without the tools)
set -euo pipefail

command -v yq >/dev/null || { printf '%s\n' "yq is not installed — https://github.com/mikefarah/yq#install" >&2; exit 2; }
command -v shellcheck >/dev/null || { printf '%s\n' "shellcheck is not installed — https://github.com/koalaman/shellcheck#installing" >&2; exit 2; }

# Reported only because a template became a constant word:
#   SC2043 a loop over one word          SC2050 SC2194 a constant expression
#   SC2157 -n on a literal               SC2170 a word in a numeric test
#   SC2221 SC2222 two case patterns that are both __T__
#   SC2242 `exit 1{{end}}` read as `exit 1__T__`
# And because a variable a shared prelude sets, spliced in by a template,
# is invisible once the template is a word:
#   SC2034 assigned and never read       SC2154 read and never assigned
EXCLUDE=SC2034,SC2043,SC2050,SC2154,SC2157,SC2170,SC2194,SC2221,SC2222,SC2242

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

found=0
for file in "$@"; do
  # One line per command: the task, its index, and the command in base64 so a
  # newline or a tab in it survives the trip.
  yq -o tsv '
    .tasks // {} | to_entries[] | .key as $t
    | (.value.cmds // []) | to_entries[]
    | [$t, .key, ((.value | select(tag == "!!str")) // .value.cmd // "" | @base64)]
  ' "$file" > "$work/cmds"
  while IFS=$'\t' read -r task idx b64; do
    [ -n "$b64" ] || continue
    B64=$b64 perl -MMIME::Base64 -e 'print decode_base64($ENV{B64})' \
      | perl -0777 -pe 's/\{\{.*?\}\}/__T__/gs' > "$work/cmd.sh"
    if ! shellcheck -s bash -S warning -e "$EXCLUDE" -f gcc "$work/cmd.sh" > "$work/out" 2>&1; then
      F=$file T=$task I=$idx awk '{ sub(/^[^:]*:/, ""); printf "%s: task %s, cmds[%s]: line %s\n", ENVIRON["F"], ENVIRON["T"], ENVIRON["I"], $0 }' "$work/out"
      found=1
    fi
  done < "$work/cmds"
done

exit "$found"
