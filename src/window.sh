#!/bin/bash

# Print the number of seconds until the current window closes, or 0 outside it.
window_remaining() {
    local window=$1 now=$2 clock='([01][0-9]|2[0-3]):([0-5][0-9])'
    local start end minute hhmm
    if [[ ! $window =~ ^$clock-$clock$ || ${window%-*} == "${window#*-}" ]]; then
        echo 'BACKUP_WINDOW must contain two distinct times in HH:MM-HH:MM format.' >&2
        return 1
    fi
    start=$((10#${BASH_REMATCH[1]}${BASH_REMATCH[2]}))
    end=$((10#${BASH_REMATCH[3]}${BASH_REMATCH[4]}))

    # Step through real minutes in TZ. This handles skipped and repeated local
    # times without guessing which occurrence of the closing time to use.
    for ((minute = now - now % 60; ; minute += 60)); do
        printf -v hhmm '%(%H%M)T' "$minute" || return 1
        if (( start < end )); then
            (( start <= 10#$hhmm && 10#$hhmm < end )) || break
        else
            (( start <= 10#$hhmm || 10#$hhmm < end )) || break
        fi
    done
    echo "$((minute > now ? minute - now : 0))"
}
