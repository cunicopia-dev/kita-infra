#!/usr/bin/env bash
# dispatch.sh — one-command task dispatch for the Agent Git Workflow (GH-359).
#
# Usage:
#   scripts/shell/dispatch.sh <issue#> [<issue#>...] [flags]   dispatch worker(s)
#   scripts/shell/dispatch.sh watch <issue#>                   tail a worker until DONE
#   scripts/shell/dispatch.sh ready                            dispatch every open dispatch:ready issue, up to the cap
#   scripts/shell/dispatch.sh heartbeat [--check]              show, or alert on, the poller heartbeat
#   scripts/shell/dispatch.sh workers                          list the live dispatched workers
#   scripts/shell/dispatch.sh repos add <path>|list|remove <p>  the bundle of repos a sweep visits
#   scripts/shell/dispatch.sh ready --all                      one sweep over every repo in the bundle
#   scripts/shell/dispatch.sh cron install|remove|status [--every N]   poll `ready` every N min (default 5)
#   scripts/shell/dispatch.sh automation ...                   scheduled generators (orca automations)
#
# Flags:
#   --model fable|opus|sonnet|haiku   claude model (default: auto-size from labels)
#   --agent claude|codex              worker CLI (default: claude)
#   --max-concurrent N                live workers allowed (default 10, $DISPATCH_MAX_CONCURRENT)
#   --every N                         poll cadence in minutes (default 5); recorded in the heartbeat
#   --all                             ready/cron: act on the whole bundle, not this repo
#   --no-agent                        create the worktree only
#   --dry-run                         show resolution, create nothing
#
# Auto-sizing (no --model given): size:small -> sonnet, everything else -> opus.
# Workers always run with permissions skipped — the worktree is the isolation.
set -euo pipefail

usage() { grep '^#' "$0" | sed 's/^# \{0,1\}//' | sed -n '/^Usage:/,/^Workers always/p'; exit 2; }

MODE=dispatch
case "${1:-}" in watch|ready|cron|automation|heartbeat|workers|repos) MODE="$1"; shift ;; esac
EVERY=5
# The cap is on LIVE WORKERS, not on the poll: polling is a few gh queries, but
# each dispatch is a worktree, a terminal and a billed agent session. This is a
# quota guard, so a slot is held by a RUNNING AGENT and by nothing else.
MAX_CONCURRENT="${DISPATCH_MAX_CONCURRENT:-10}"
CHECK=0 ALL=0

ISSUES=() MODEL="" AGENT=claude NO_AGENT=0 DRY_RUN=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --model)    MODEL="$2"; shift 2 ;;
    --agent)    AGENT="$2"; shift 2 ;;
    --no-agent) NO_AGENT=1; shift ;;
    --dry-run)  DRY_RUN=1; shift ;;
    --every)    EVERY="$2"; shift 2 ;;
    --max-concurrent) MAX_CONCURRENT="$2"; shift 2 ;;
    --check)    CHECK=1; shift ;;
    --all)      ALL=1; shift ;;
    -h|--help)  usage ;;
    [0-9]*)     ISSUES+=("$1"); shift ;;
    *) [[ "$MODE" == dispatch || "$MODE" == watch ]] && { echo "unknown arg: $1" >&2; usage; }
       ISSUES+=("$1"); shift ;;   # cron/automation subcommand words
  esac
done
[[ ${#ISSUES[@]} -gt 0 || "$MODE" == ready || "$MODE" == heartbeat || "$MODE" == workers || "$MODE" == repos ]] || usage
[[ "$EVERY" =~ ^[0-9]+$ && "$EVERY" -gt 0 ]] || { echo "--every must be a positive integer" >&2; exit 2; }
[[ "$MAX_CONCURRENT" =~ ^[0-9]+$ ]] || { echo "--max-concurrent must be a non-negative integer" >&2; exit 2; }
[[ "$MODEL" == "codex" ]] && { AGENT=codex; MODEL=""; }

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || true)"
REPO_SEL="path:$REPO_ROOT"

for tool in gh jq git; do command -v "$tool" >/dev/null || { echo "$tool not found" >&2; exit 1; }; done

# The Orca CLI is `orca-ide` on Linux and `orca` on macOS. Never trust the bare
# name on Linux: Ubuntu ships the GNOME screen reader as /usr/bin/orca, and it
# answers `status --json` with a usage error. That shadow made every dispatch
# exit "orca app is not running". Resolve by name where the name is unambiguous,
# by probe where it is not. Override with $ORCA_BIN.
orca_resolve() {
  local c
  for c in ${ORCA_BIN:+"$ORCA_BIN"} orca-ide "$HOME/.local/bin/orca-ide"; do
    command -v "$c" >/dev/null 2>&1 && { ORCA_BIN="$c"; return 0; }
  done
  command -v orca >/dev/null 2>&1 \
    && command orca status --json 2>/dev/null | jq -e . >/dev/null 2>&1 \
    && { ORCA_BIN=orca; return 0; }
  return 1
}
# Every call site says `orca`; this function is what they reach. `command` skips
# the function, so no recursion when $ORCA_BIN is itself `orca`.
orca() { command "$ORCA_BIN" "$@"; }

case "$MODE" in
  dispatch|watch|ready|automation)
    [[ -n "$REPO_ROOT" ]] || { echo "not inside a git repository" >&2; exit 1; }
    orca_resolve || { echo "orca CLI not found (install the Orca app CLI, or set ORCA_BIN)" >&2; exit 1; }
    orca status --json >/dev/null || { echo "orca app is not running (try: orca open)" >&2; exit 1; } ;;
esac

watch_issue() {
  local n="$1" deadline=$((SECONDS + 3600)) handle out
  handle="$(orca terminal list --worktree "issue:$n" --json 2>/dev/null \
    | jq -r '.result.terminals[0].handle // empty')"
  [[ -n "$handle" ]] || { echo "no terminal found for issue:$n" >&2; exit 1; }
  echo "watching $handle for DONE GH-$n (up to 60m)..."
  while (( SECONDS < deadline )); do
    orca terminal wait --terminal "$handle" --for tui-idle --timeout-ms 300000 --json >/dev/null || true
    out="$(orca terminal read --terminal "$handle" --limit 2000 --json | jq -r '[.result.terminal.tail // [] | .[]] | join("\n")')"
    if grep -q "DONE GH-$n" <<<"$out"; then
      grep -A4 "DONE GH-$n" <<<"$out" | head -8
      return 0
    fi
  done
  echo "timeout: no DONE after 60m; last screen:"; tail -15 <<<"$out"
  return 1
}

if [[ "$MODE" == "watch" ]]; then watch_issue "${ISSUES[0]}"; exit $?; fi

SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
# State is namespaced per repo so several projects can poll at once. The lock,
# the log and the heartbeat are per repo; the worker registry is deliberately
# SHARED, because the quota it guards is one account-wide budget.
STATE_ROOT="$HOME/.local/state/dispatch"
REPO_KEY="$(git config --get remote.origin.url 2>/dev/null \
  | sed -E 's|\.git$||; s|.*[:/]([^/]+)/([^/]+)$|\1-\2|')"
[[ -n "$REPO_KEY" ]] || REPO_KEY="$(basename "${REPO_ROOT:-local}")"
LOG_DIR="$STATE_ROOT/$REPO_KEY"; mkdir -p "$LOG_DIR"

HEARTBEAT="$LOG_DIR/heartbeat.json"
WORKER_DIR="$STATE_ROOT/workers"
BUNDLE="${DISPATCH_BUNDLE:-$STATE_ROOT/repos}"

# Repos in the bundle, comments and blank lines dropped.
bundle_repos() {
  [[ -f "$BUNDLE" ]] || return 0
  sed -E 's/[[:space:]]*#.*//' "$BUNDLE" | while IFS= read -r r; do
    [[ -n "$r" ]] && echo "$r"
  done
}

if [[ "$MODE" == "repos" ]]; then
  mkdir -p "$STATE_ROOT"; touch "$BUNDLE"
  case "${ISSUES[0]:-list}" in
    add)    R="$(cd "${ISSUES[1]:?path required}" 2>/dev/null && git rev-parse --show-toplevel)" \
              || { echo "not a git repository: ${ISSUES[1]:-}" >&2; exit 1; }
            # Not `bundle_repos | grep -q`: pipefail reports the SIGPIPE the
            # early-exiting grep causes, and every add would look like a miss.
            CUR="$(bundle_repos)"
            grep -qxF "$R" <<<"$CUR" || echo "$R" >> "$BUNDLE"
            echo "in the bundle:"; bundle_repos ;;
    remove) R="${ISSUES[1]:?path required}"
            grep -vxF "$R" "$BUNDLE" > "$BUNDLE.tmp" && mv "$BUNDLE.tmp" "$BUNDLE"; echo "removed: $R" ;;
    list)   bundle_repos ;;
    *) usage ;;
  esac
  exit 0
fi

# The cap counts agents this dispatcher started and that are STILL RUNNING.
# Issue labels are the wrong measure: an issue stays open long after its worker
# exits, and issues are kept open for reasons that have nothing to do with quota.
register_worker() {  # <issue> <worktree path>
  mkdir -p "$WORKER_DIR"; printf '%s\n' "$2" > "$WORKER_DIR/$REPO_KEY#$1"
}

# True when one of $2 (pids) is running in, or under, worktree $1.
worker_alive() {
  local path="$1" p cwd
  [[ -n "$path" ]] || return 1
  for p in $2; do
    # readlink on /proc/<pid>/cwd is instant; lsof hangs on long-lived
    # claude processes (observed Sep 2026: lsof blocked >3s on every one).
    cwd="$(readlink "/proc/$p/cwd" 2>/dev/null || true)"
    case "$cwd" in "$path"|"$path"/*) return 0 ;; esac
  done
  return 1
}

# Count live workers and prune the entries whose agent has exited.
live_workers() {
  local f path pids n=0 age
  mkdir -p "$WORKER_DIR"
  pids="$(pgrep -x claude 2>/dev/null || true; pgrep -x codex 2>/dev/null || true)"
  for f in "$WORKER_DIR"/*; do
    [[ -e "$f" ]] || continue
    path="$(cat "$f" 2>/dev/null || true)"
    if worker_alive "$path" "$pids"; then n=$(( n + 1 )); continue; fi
    # Grace: a freshly launched agent has not claimed its cwd yet.
    # Portable mtime-in-seconds: macOS `stat -f %m`, Linux `stat -c %Y`.
    # (The macOS-only form printed "File: ..." on Linux, crashing this
    # arithmetic under `set -u` with "File: unbound variable".)
    local mtime_s
    if [[ "$(uname -s)" == "Darwin" ]]; then mtime_s=$(stat -f %m "$f" 2>/dev/null || echo 0);
    else mtime_s=$(stat -c %Y "$f" 2>/dev/null || echo 0); fi
    age=$(( $(date +%s) - mtime_s ))
    if (( age < 180 )); then n=$(( n + 1 )); else rm -f "$f"; fi
  done
  echo "$n"
}

# One sweep over the bundle. Each repo re-enters this script, so it keeps its
# own lock, log and heartbeat; the cap and the registry stay shared, and the
# slot count is recomputed per repo as the sweep fills it.
if [[ "$MODE" == "ready" && "$ALL" == 1 ]]; then
  REPOS=(); while IFS= read -r r; do REPOS+=("$r"); done < <(bundle_repos)
  [[ ${#REPOS[@]} -gt 0 ]] || { echo "$(date -u +%FT%TZ) bundle is empty ($BUNDLE)"; exit 0; }
  # Rotate the order every pass so the first repo cannot starve the rest at the cap.
  OFFSET=$(( 10#$(date +%M) % ${#REPOS[@]} ))
  SWEEP=() ; for i in $(seq 0 $(( ${#REPOS[@]} - 1 ))); do
    SWEEP+=("${REPOS[$(( (i + OFFSET) % ${#REPOS[@]} ))]}")
  done
  RC=0
  for r in "${SWEEP[@]}"; do
    if [[ -d "$r/.git" || -f "$r/.git" ]]; then
      PASS_ARGS=(ready --every "$EVERY" --max-concurrent "$MAX_CONCURRENT")
      [[ "$DRY_RUN" == 1 ]] && PASS_ARGS+=(--dry-run)
      ( cd "$r" && "$SELF" "${PASS_ARGS[@]}" ) || RC=1
    else
      echo "$(date -u +%FT%TZ) skipped, not a checkout: $r" >&2; RC=1
    fi
  done
  # The bundle keeps its own heartbeat: the watchdog watches the sweep, not one repo.
  [[ "$DRY_RUN" == 0 ]] && printf '{"ts":%s,"every":%s,"repos":%s,"running":%s,"max":%s,"dispatched":0}\n' \
    "$(date +%s)" "$EVERY" "${#REPOS[@]}" "$(live_workers)" "$MAX_CONCURRENT" > "$STATE_ROOT/heartbeat.json"
  exit $RC
fi

if [[ "$MODE" == "workers" ]]; then
  COUNT="$(live_workers)"
  for f in "$WORKER_DIR"/*; do [[ -e "$f" ]] && echo "$(basename "$f")  $(cat "$f")"; done
  echo "$COUNT live worker(s) across all repos, max $MAX_CONCURRENT"
  exit 0
fi

# The heartbeat answers "did the loop run?", which the log cannot: an undrained
# queue and an empty queue produce the same silence. Written on EVERY completed
# pass, above all on one that dispatches nothing.
write_heartbeat() {  # <running> <dispatched>
  [[ "$DRY_RUN" == 0 ]] || return 0   # a dry run must not touch state
  printf '{"ts":%s,"every":%s,"running":%s,"max":%s,"dispatched":%s}\n' \
    "$(date +%s)" "$EVERY" "$1" "$MAX_CONCURRENT" "$2" > "$HEARTBEAT.tmp" \
    && mv "$HEARTBEAT.tmp" "$HEARTBEAT"
}

heartbeat_alert() {  # <message>
  echo "$(date -u +%FT%TZ) HEARTBEAT STALE: $1" | tee -a "$LOG_DIR/ready.log" >&2
  # Swap this line for the channel you want (Slack, gh issue comment, PagerDuty).
  command -v osascript >/dev/null \
    && osascript -e "display notification \"$1\" with title \"dispatch: ready-poller is down\"" >/dev/null 2>&1 || true
}

# Alive means: seen within three of its own polling intervals.
heartbeat_check() {
  local ts every age limit
  [[ -f "$HEARTBEAT" ]] || { heartbeat_alert "no heartbeat at $HEARTBEAT — the poller has never completed a pass"; return 1; }
  ts="$(jq -r '.ts // 0' "$HEARTBEAT")"
  every="$(jq -r '.every // 5' "$HEARTBEAT")"
  # Never feed a file-sourced string to $(( )): bash evaluates array subscripts there.
  [[ "$ts" =~ ^[0-9]+$ ]] || ts=0
  [[ "$every" =~ ^[0-9]+$ && "$every" -gt 0 ]] || every=5
  age=$(( $(date +%s) - ts ))
  limit=$(( 3 * every * 60 ))
  if (( age > limit )); then
    heartbeat_alert "ready-poller silent for $((age / 60))m; it polls every ${every}m (limit $((limit / 60))m)"
    return 1
  fi
  echo "heartbeat ok: ${age}s old, every ${every}m, $(jq -r '.running' "$HEARTBEAT")/$(jq -r '.max' "$HEARTBEAT") workers running"
}

[[ "$ALL" == 1 ]] && HEARTBEAT="$STATE_ROOT/heartbeat.json"

if [[ "$MODE" == "heartbeat" ]]; then
  if [[ "$CHECK" == 1 ]]; then heartbeat_check; exit $?; fi
  cat "$HEARTBEAT" 2>/dev/null || { echo "no heartbeat at $HEARTBEAT" >&2; exit 1; }
  exit 0
fi

if [[ "$MODE" == "automation" ]]; then
  # shellcheck source=dispatch-lib/automations.sh
  source "$(dirname "$SELF")/dispatch-lib/automations.sh"
  automation_main "${ISSUES[@]}"; exit $?
fi

if [[ "$MODE" == "cron" ]]; then
  # Keyed tags. A bare legacy tag is stripped on install only, never on remove,
  # so installing for one repo cannot delete another repo's poller.
  # --all installs ONE entry that sweeps the bundle, keyed "bundle".
  KEY="$REPO_KEY"; READY="ready"; CRON_LOG="$LOG_DIR/ready.log"
  if [[ "$ALL" == 1 ]]; then
    KEY=bundle; READY="ready --all"; CRON_LOG="$STATE_ROOT/bundle.log"
  fi
  TAG="# dispatch-ready-poller:$KEY"
  WTAG="# dispatch-heartbeat-watchdog:$KEY"
  # Anchor on the FULL tag, "# " included. Unanchored, "dispatch-ready-poller$"
  # also matches a neighbour's "# c4-dispatch-ready-poller", and install would
  # delete another tool's cron line.
  MINE="# dispatch-ready-poller:$KEY\$|# dispatch-heartbeat-watchdog:$KEY\$"
  LEGACY="# dispatch-ready-poller\$|# dispatch-heartbeat-watchdog\$"
  # The assignments go in FRONT OF THE SCRIPT, not in front of `cd`: in sh,
  # `PATH=… cd dir && cmd` scopes the assignment to `cd`, so cmd ran on cron's
  # bare /usr/bin:/bin and could not find gh, jq or orca. That shape is what
  # killed this poller for a day.
  # $HOME/.local/bin FIRST: the Orca CLI installs there as `orca-ide`, and on
  # Ubuntu /usr/bin/orca is the screen reader, not the CLI.
  ENV="PATH=$HOME/.local/bin:/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin HOME=$HOME"
  # The checkout the SCRIPT lives in, never the cwd: installing from a task
  # worktree would point the poller at a directory that cleanup deletes.
  CRON_ROOT="$(git -C "$(dirname "$SELF")" rev-parse --show-toplevel)"
  # --every is baked in so the heartbeat records the real cadence, not the default.
  LINE="*/$EVERY * * * * cd $CRON_ROOT && $ENV $SELF $READY --every $EVERY --max-concurrent $MAX_CONCURRENT >> $CRON_LOG 2>&1 $TAG"
  # The poller cannot report its own death, so a second entry watches the file.
  WEVERY=$(( EVERY * 3 )); (( WEVERY > 30 )) && WEVERY=30
  WCHECK="heartbeat --check"; [[ "$ALL" == 1 ]] && WCHECK="heartbeat --check --all"
  WLINE="*/$WEVERY * * * * cd $CRON_ROOT && $ENV $SELF $WCHECK >> $CRON_LOG 2>&1 $WTAG"
  case "${ISSUES[0]:-status}" in
    install) { crontab -l 2>/dev/null | grep -Ev "$MINE" | grep -Ev "$LEGACY"; echo "$LINE"; echo "$WLINE"; } | crontab - \
               && echo "installed: $KEY polls every $EVERY min, max $MAX_CONCURRENT workers (all repos), watchdog every $WEVERY min -> $CRON_LOG" ;;
    remove)  crontab -l 2>/dev/null | grep -Ev "$MINE" | crontab - && echo "removed: $KEY" ;;
    status)  crontab -l 2>/dev/null | grep -E "$MINE" || echo "not installed for $KEY"
             heartbeat_check || true
             echo "--- last log lines:"; tail -5 "$LOG_DIR/ready.log" 2>/dev/null || true ;;
    *) usage ;;
  esac
  exit 0
fi

if [[ "$MODE" == "ready" ]]; then
  # Poor man's push: GitHub desired state -> dispatch. Idempotent; cron-safe.
  # mkdir is the portable atomic lock (no flock on macOS). Stale after 30 min.
  LOCK="$LOG_DIR/ready.lock"
  if ! mkdir "$LOCK" 2>/dev/null; then
    if [[ -n "$(find "$LOCK" -mmin +30 2>/dev/null)" ]]; then rmdir "$LOCK"; mkdir "$LOCK"; else echo "$(date -u +%FT%TZ) another poll is running"; exit 0; fi
  fi
  trap 'rmdir "$LOCK" 2>/dev/null' EXIT
  ELIGIBLE=()
  while IFS= read -r n; do [[ -n "$n" ]] && ELIGIBLE+=("$n"); done < <(gh issue list --state open --label "dispatch:ready" --limit 50 --json number --jq '.[].number' | sort -n)
  RUNNING="$(live_workers)"
  SLOTS=$(( MAX_CONCURRENT - RUNNING )); (( SLOTS < 0 )) && SLOTS=0
  ISSUES=(); DEFERRED=()
  for n in ${ELIGIBLE[@]+"${ELIGIBLE[@]}"}; do
    if (( ${#ISSUES[@]} < SLOTS )); then ISSUES+=("$n"); else DEFERRED+=("$n"); fi
  done
  echo "$(date -u +%FT%TZ) ready: ${#ELIGIBLE[@]} eligible${ELIGIBLE[0]+ (${ELIGIBLE[*]})}"
  # Deferred issues keep their dispatch:ready label; the next pass picks them up.
  echo "cap: $RUNNING running, max $MAX_CONCURRENT — taking ${#ISSUES[@]} of ${#ELIGIBLE[@]}${DEFERRED[0]+ (deferred: ${DEFERRED[*]})}"
  if [[ ${#ISSUES[@]} -eq 0 ]]; then write_heartbeat "$RUNNING" 0; exit 0; fi
fi

dispatch_issue() {
  local ISSUE="$1"

  # 1. Read the issue.
  local ISSUE_JSON STATE TITLE BODY LABELS
  ISSUE_JSON="$(gh issue view "$ISSUE" --json title,body,state,labels)"
  STATE="$(jq -r .state <<<"$ISSUE_JSON")"
  [[ "$STATE" == "OPEN" ]] || { echo "issue #$ISSUE is $STATE, not OPEN" >&2; return 1; }
  TITLE="$(jq -r .title <<<"$ISSUE_JSON")"
  BODY="$(jq -r .body <<<"$ISSUE_JSON")"
  LABELS="$(jq -r '[.labels[].name] | join(",")' <<<"$ISSUE_JSON")"

  # 2. Model: explicit flag wins; else auto-size from labels.
  local WMODEL="$MODEL"
  if [[ -z "$WMODEL" && "$AGENT" == "claude" ]]; then
    case "$LABELS" in *size:small*) WMODEL=sonnet ;; *) WMODEL=opus ;; esac
  fi

  # 3. Release branch: issue text first, else newest origin/release/*.
  local RELEASE
  RELEASE="$(grep -oE 'release/[0-9]+\.[0-9]+\.[0-9]+' <<<"$BODY"$'\n'"$TITLE" | head -1 || true)"
  [[ -n "$RELEASE" ]] || RELEASE="$(git branch -r --list 'origin/release/*' | sed 's|.*origin/||' | sort -V | tail -1)"
  git rev-parse --verify --quiet "origin/$RELEASE" >/dev/null \
    || { echo "origin/$RELEASE does not exist" >&2; return 1; }

  # 4. Slug + branch.
  local SLUG BRANCH
  SLUG="$(tr '[:upper:]' '[:lower:]' <<<"$TITLE" | sed -E 's/[^a-z0-9]+/ /g' \
    | awk '{ n=0; out=""; for (i=1;i<=NF;i++) { if (length($i)<3 && n>0) continue; out=out (n?"-":"") $i; if (++n==4) break } print out }')"
  BRANCH="task/${ISSUE}-${SLUG}"

  echo "issue:   #$ISSUE $TITLE"
  echo "release: $RELEASE"
  echo "branch:  $BRANCH"
  [[ "$NO_AGENT" == 1 ]] || echo "worker:  $AGENT${WMODEL:+ ($WMODEL)} [permissions skipped]"

  # 5. Idempotency: adopt an existing worktree for this issue.
  local EXISTING WT_ID WT_PATH
  EXISTING="$(orca worktree list --repo "$REPO_SEL" --json \
    | jq -r --arg n "$ISSUE" --arg b "refs/heads/task/$ISSUE-" \
      '.result.worktrees[]? | select(.isMainWorktree|not) | select(((.linkedIssue // -1)|tostring==$n) or (.branch // "" | startswith($b))) | .id + "\t" + .path' \
    | head -1)"
  if [[ -n "$EXISTING" ]]; then
    WT_PATH="${EXISTING#*$'\t'}"
    echo "adopted: existing worktree $WT_PATH"
    [[ "$DRY_RUN" == 0 ]] && register_worker "$ISSUE" "$WT_PATH"
    echo "         (watch: scripts/shell/dispatch.sh watch $ISSUE)"
    [[ "$LABELS" == *dispatch:ready* && "$DRY_RUN" == 0 ]] && gh issue edit "$ISSUE" --remove-label "dispatch:ready" --add-label "dispatch:running" >/dev/null
    return 0
  fi
  if [[ "$DRY_RUN" == 1 ]]; then echo "dry-run: would create worktree + dispatch"; return 0; fi

  # 6. Create the worktree (bare — agent argv needs the two-step path).
  local CREATED
  CREATED="$(orca worktree create --repo "$REPO_SEL" --name "${ISSUE}-${SLUG}" \
    --issue "$ISSUE" --base-branch "$RELEASE" --no-parent --json)"
  WT_ID="$(jq -r '.result.worktree.id' <<<"$CREATED")"
  WT_PATH="${WT_ID#*::}"

  # 7. Enforce the branch name.
  [[ "$(git -C "$WT_PATH" branch --show-current)" == "$BRANCH" ]] || git -C "$WT_PATH" branch -m "$BRANCH"

  echo "created: $WT_PATH"
  if [[ "$NO_AGENT" == 0 ]]; then
    # 8. Launch the worker with full argv, wait for the TUI, send the brief.
    local CMD PROMPT FALLBACK AGENT_HANDLE
    case "$AGENT" in
      claude) CMD="claude --model $WMODEL --dangerously-skip-permissions" ;;
      codex)  CMD="codex --dangerously-bypass-approvals-and-sandbox${WMODEL:+ -m $WMODEL}" ;;
      *) echo "unsupported agent: $AGENT" >&2; return 1 ;;
    esac
    FALLBACK="$(orca terminal list --worktree "id:$WT_ID" --json | jq -r '.result.terminals[0].handle // empty')"
    AGENT_HANDLE="$(orca terminal create --worktree "id:$WT_ID" --title "worker-$ISSUE" --command "$CMD" --json \
      | jq -r '.result.terminal.handle // .result.handle')"
    orca terminal wait --terminal "$AGENT_HANDLE" --for tui-idle --timeout-ms 120000 --json >/dev/null
    # Single line: in a TUI, a newline submits early.
    PROMPT="You are a task-worker in the Agent Git Workflow (see CLAUDE.md). Issue: GH-$ISSUE — $TITLE. Release branch: $RELEASE. Task branch: $BRANCH (rename with 'git branch -m $BRANCH' if it differs). Read the full issue with 'gh issue view $ISSUE'. Implement it, run relevant checks, commit. Before reporting DONE, comment on the issue with 'gh issue comment $ISSUE': root cause or approach, what changed (commit SHA), what was left out and why, follow-on work worth its own issue. Then report DONE GH-$ISSUE with the compact block. Do not merge."
    orca terminal send --terminal "$AGENT_HANDLE" --text "$PROMPT" --enter --json >/dev/null
    # Close the pre-agent fallback shell only if it is a fresh unused shell.
    if [[ -n "$FALLBACK" && "$FALLBACK" != "$AGENT_HANDLE" ]]; then
      local FTXT
      FTXT="$(orca terminal read --terminal "$FALLBACK" --json | jq -r '[.result.terminal.tail // [] | .[]] | join("\n")' | grep -cv '^\s*$' || true)"
      [[ "${FTXT:-9}" -le 3 ]] && orca terminal close --terminal "$FALLBACK" --json >/dev/null || true
    fi
    register_worker "$ISSUE" "$WT_PATH"
    echo "worker:  running (terminal $AGENT_HANDLE)"
  fi

  # 9. Flip the eligibility label: ready -> running.
  [[ "$LABELS" == *dispatch:ready* ]] && gh issue edit "$ISSUE" --remove-label "dispatch:ready" --add-label "dispatch:running" >/dev/null

  # 10. Record the selection on the issue.
  gh issue comment "$ISSUE" -b "Dispatched. release: \`$RELEASE\` branch: \`$BRANCH\` worker: \`$AGENT${WMODEL:+/$WMODEL}\` worktree: \`$WT_PATH\`" >/dev/null

  echo "DISPATCHED GH-$ISSUE"
}

RC=0 DISPATCHED=0
for n in "${ISSUES[@]}"; do
  if dispatch_issue "$n"; then DISPATCHED=$(( DISPATCHED + 1 )); else RC=1; fi
  echo
done
[[ "$MODE" == "ready" ]] && write_heartbeat "${RUNNING:-0}" "$DISPATCHED"
exit $RC
