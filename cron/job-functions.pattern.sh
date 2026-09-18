#!/bin/bash
# job-functions.sh — library of batch jobs, sourced by crontab lines.
#
# Pattern extracted from a production cron_functions.sh (462 lines, ~15 jobs).
# The reusable shape:
#   - one shell function per job (the crontab line just calls it)
#   - every job activates its venv / cd's to its directory itself
#   - log_success / log_error write to shared log files with timestamps
#   - failures are logged, never silent
#
# Install: cp to $HOME/job-functions.sh and reference from crontab.example.

export APP_PATH="${APP_PATH:-$HOME/app}"
LOG_DIR="$HOME/logs"
mkdir -p "$LOG_DIR"

log_success() { echo "$(date): SUCCESS - $1" >> "$LOG_DIR/execution.log"; }
log_error()   { echo "$(date): ERROR - $1"   >> "$LOG_DIR/error.log"; }

nightly_job() {
    source "$APP_PATH/venv/bin/activate" || { log_error "venv activation failed"; return 1; }
    cd "$APP_PATH/jobs" || { log_error "jobs directory not found"; return 1; }
    python3 nightly.py "$@" \
        && log_success "nightly_job" \
        || { log_error "nightly_job failed"; return 1; }
}

refresh_job() {
    source "$APP_PATH/venv/bin/activate" || { log_error "venv activation failed"; return 1; }
    cd "$APP_PATH/jobs" || { log_error "jobs directory not found"; return 1; }
    python3 refresh.py "$@" \
        && log_success "refresh_job" \
        || { log_error "refresh_job failed"; return 1; }
}
