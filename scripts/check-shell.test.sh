#!/usr/bin/env bash
# Cases for check-shell.sh: what it must report and what it must let pass.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

failures=0

# expect <reported|clean> <name> <taskfile body>
expect() {
  want=$1 name=$2 body=$3
  file="$work/$name.yaml"
  printf '%s\n' "$body" > "$file"
  if bash "$here/check-shell.sh" "$file" > "$work/out" 2>&1; then got=clean; else got=reported; fi
  if [ "$got" = "$want" ]; then
    printf '%s\n' "✔ $name: $got"
  else
    printf '%s\n' "✖ $name: want $want, got $got" >&2
    cat "$work/out" >&2
    failures=$((failures + 1))
  fi
}

expect clean plain-command 'version: "3"
tasks:
  t:
    cmds:
      - printf "%s\n" "hello"'

expect clean template-as-a-word 'version: "3"
tasks:
  t:
    cmds:
      - printf "%s\n" {{.X | q}}
      - '\''{{if .Y}}printf "%s\n" y; exit 1{{end}}'\'''

expect clean no-tasks 'version: "3"
vars:
  X: 1'

expect clean a-task-call 'version: "3"
tasks:
  t:
    cmds:
      - task: other
      - printf "%s\n" finished'

expect reported unclosed-if 'version: "3"
tasks:
  t:
    cmds:
      - |-
        if [ -n "$X" ]; then
          printf "%s\n" x'

expect reported in-the-cmd-form 'version: "3"
tasks:
  t:
    cmds:
      - cmd: |-
          cd "$HOME"
          printf "%s\n" here
        silent: true'

expect reported a-later-command 'version: "3"
tasks:
  t:
    cmds:
      - printf "%s\n" fine
      - for f in $(ls); do printf "%s\n" "$f"; done'

[ "$failures" = 0 ]
