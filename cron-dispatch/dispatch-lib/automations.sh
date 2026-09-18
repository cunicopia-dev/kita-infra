#!/usr/bin/env bash
# dispatch-lib/automations.sh — thin, opinionated wrapper over `orca automations`.
# Sourced by dispatch.sh. Automations here are GENERATORS: an agent on a clock
# that inspects something and files GitHub issues labeled dispatch:ready.
# They never implement and never dispatch — the cron poller does execution.

automation_usage() {
  cat <<'EOF'
dispatch.sh automation <command>
  add <name> --trigger <hourly|daily|weekdays|weekly|cron> [--time HH:MM] [--day 0-6]
             --inspect "<what to look at>" [--provider claude|codex] [--enabled]
  list | show <id> | run <id> | runs <id> | remove <id>
  enable <id> | disable <id>

`add` creates a disabled generator by default. Test it with `run`, then `enable`.
EOF
  exit 2
}

generator_prompt() {
  local inspect="$1"
  cat <<EOF
You are a scheduled task GENERATOR for this repo. You file work; you never do it.
Inspect: $inspect
For each finding that deserves engineering time, create one GitHub issue with
'gh issue create' following .claude/skills/issue-formatter/SKILL.md (domain,
size, priority, add_to_project, milestone). Add the label
dispatch:ready so the dispatcher picks it up. Before creating, search open
issues to avoid duplicates ('gh issue list --search'). Do not implement
anything, do not create worktrees, do not dispatch, do not merge. Finish with
one line per issue created: '#<number> <title>', or 'NO FINDINGS'.
EOF
}

automation_main() {
  local cmd="${1:-}"; shift || true
  case "$cmd" in
    add)
      local name="${1:-}"; shift || automation_usage
      local trigger="" time="" day="" inspect="" provider=claude enabled=--disabled
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --trigger)  trigger="$2"; shift 2 ;;
          --time)     time="$2"; shift 2 ;;
          --day)      day="$2"; shift 2 ;;
          --inspect)  inspect="$2"; shift 2 ;;
          --provider) provider="$2"; shift 2 ;;
          --enabled)  enabled=--enabled; shift ;;
          *) echo "unknown flag: $1" >&2; automation_usage ;;
        esac
      done
      [[ -n "$name" && -n "$trigger" && -n "$inspect" ]] || automation_usage
      local release
      release="$(git branch -r --list 'origin/release/*' | sed 's|.*origin/||' | sort -V | tail -1)"
      local args=(automations create --name "$name" --trigger "$trigger" --provider "$provider"
        --repo "$REPO_SEL" --workspace-mode new-per-run --base-branch "$release"
        --precheck "gh auth status" $enabled --prompt "$(generator_prompt "$inspect")" --json)
      [[ -n "$time" ]] && args+=(--time "$time")
      [[ -n "$day" ]]  && args+=(--day "$day")
      orca "${args[@]}" | jq -r '.result.automation // .result | "created: \(.id)  \(.name)  [\(.rrule)]  enabled=\(.enabled)"'
      ;;
    list)    orca automations list --json | jq -r '.result.automations[]? | "\(.id)  \(.name)  [\(.rrule)]  \(.agentId)  enabled=\(.enabled)  next=\(.nextRunAt/1000|todate)"' ;;
    show)    orca automations show "$1" --json | jq '.result.automation' ;;
    run)     orca automations run "$1" --json | jq -c '{ok, run: .result}' ;;
    runs)    orca automations runs --id "$1" --json | jq -r '.result.runs[]? | "\(.startedAt // .createdAt)  \(.status)  \(.summary // "")"' ;;
    remove)  orca automations remove "$1" --json | jq -c '.ok' ;;
    enable)  orca automations edit "$1" --enabled --json | jq -c '.ok' ;;
    disable) orca automations edit "$1" --disabled --json | jq -c '.ok' ;;
    *) automation_usage ;;
  esac
}
