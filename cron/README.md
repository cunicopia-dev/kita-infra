# Batch-job cron pattern

A slim, generic version of the production batch cron (15 jobs on a schedule).

## The shape

- **`crontab.example`**: set `SHELL`/`PATH` (cron's environment is bare), then
  one line per job: source the library, call one function, append to one log.
- **`job-functions.pattern.sh`**: one shell function per job. Each function
  activates its own venv, cd's to its own directory, and logs success/failure
  with timestamps to shared log files. Failures are logged, never silent.

```bash
cp job-functions.pattern.sh $HOME/job-functions.sh
# edit APP_PATH and the job functions, then add the crontab lines you need
crontab -e   # paste from crontab.example
```

For agent dispatch on a poller (rather than fixed batch jobs), see
`../cron-dispatch/` — the two compose: a cron line runs `dispatch.sh ready`
every N minutes, and the dispatch poller fans work out to agent workers.
