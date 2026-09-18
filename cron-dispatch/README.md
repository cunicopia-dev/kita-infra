# Cron-dispatch pattern: GitHub issues as an agent work queue

**Source**: `scripts/shell/dispatch.sh` (445 lines, verbatim copy) +
`dispatch-lib/automations.sh` (71 lines, verbatim copy). Built for the
"Agent Git Workflow" (GH-359/GH-361).

## The pattern

GitHub issue labels are the queue; git worktrees are the isolation; a cron
poller is the dispatcher:

```
cron (every N min)
  -> dispatch.sh ready            # poor man's push: GitHub desired-state -> dispatch
       -> issues labeled dispatch:ready, oldest first
       -> cap on LIVE workers (running agent processes, not labels)
       -> per issue: create worktree on task/<n>-<slug>, launch agent CLI,
                     send the brief, flip label ready -> running
       -> write heartbeat.json on EVERY pass (even when nothing dispatched)
  -> dispatch.sh heartbeat --check   # watchdog: alert if heartbeat is stale
```

Plus `dispatch.sh automation ...` — **generators**: scheduled agents that
inspect something and *file* `dispatch:ready` issues. They never implement;
the poller does execution. Separation of "find work" from "do work".

## Reusable mechanics (the parts worth stealing)

| Mechanism | How |
|---|---|
| Heartbeat file | Written every pass; watchdog alerts if older than 3x the poll interval. "Did the loop run?" — a log can't answer that; silence from an empty queue and a dead poller look identical. |
| Concurrency cap | Counts live agent *processes* (`pgrep` + cwd-under-worktree), not labels — labels stay open long after a worker exits. Fresh workers get a 3-min grace before pruning. |
| Portable lock | `mkdir` as the lock (no `flock` on macOS), stale after 30 min. |
| State namespacing | Lock/log/heartbeat per repo (`~/.local/state/dispatch/<repo>`); the worker registry is *shared* because the quota it guards is account-wide. |
| Multi-repo sweep | `--all` rotates repo order each pass so the first repo can't starve the rest at the cap. |
| Cron install | Self-installs two keyed, anchored entries (poller + watchdog) with full `PATH` in front; anchored tags so installing for one repo can't delete a neighbour's line (a real incident — see comments). |
| Auto-sizing | `size:small` label → sonnet-class model, everything else → opus-class. |
| Idempotency | Adopt an existing worktree for the issue instead of creating a duplicate. |

## Adapting to your setup

The worker backend is **Orca** (`orca terminal/worktree` CLI). To use a
different agent runner, replace `dispatch_issue`'s steps 6–8 (worktree create +
terminal launch + prompt send) and `worker_alive`'s process detection.
Everything else — labels, cap, heartbeat, cron wiring — is backend-agnostic.

Required tools: `gh`, `jq`, `git`, and your agent CLI.
`--dry-run` resolves issues and prints the plan without creating anything.
