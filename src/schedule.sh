#!/bin/bash

# Preserve the wrapper's failure through the logging pipeline and stop the loop.
set -eo pipefail

# shellcheck source=src/window.sh
source /src/window.sh

log_message() {
    stdbuf -o0 tee -a "$(get_log_file_name)"
}

get_log_file_name() {
    echo "/backup-logs/backup_$(date +%Y)_week_$(date +%U).log"
}

echo "Starting schedule script at $(date)" | log_message
mkdir -p /health || exit 1
trap 'rm -f /health/container_start_time.log.$$' EXIT
date -u '+%Y-%m-%dT%H:%M:%SZ' > /health/container_start_time.log.$$ &&
    mv -fT /health/container_start_time.log.$$ /health/container_start_time.log || exit 1

while true; do
    # The wrapper checks every repository after backups, then sleeps for any
    # unused part of SLEEP_TIME before allowing the next backup round.
    if [[ -z ${BACKUP_WINDOW:-} ]]; then
        /src/backup-wrapper.sh 2>&1 | log_message
        continue
    fi

    now=$(date +%s)
    remaining=$(window_remaining "$BACKUP_WINDOW" "$now")
    if (( remaining <= 30 )); then
        sleep "$((60 - now % 60))"
        continue
    fi

    # Leave 30 seconds for Borg and snapshot cleanup. Keep the logger outside
    # the timed process group so it can drain output during shutdown.
    status=0
    timeout --kill-after=30s "$((remaining - 30))" /src/backup-wrapper.sh 2>&1 | log_message || status=$?
    if (( status == 124 )); then
        echo "Backup window closed at $(date)" | log_message
    elif (( status != 0 )); then
        exit "$status"
    fi
done
