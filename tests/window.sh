#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck source=src/window.sh
source src/window.sh
export TZ=Europe/London

check() {
    local window=$1 instant=$2 expected=$3 now actual
    now=$(date -d "$instant" +%s)
    actual=$(window_remaining "$window" "$now")
    if [[ $actual != "$expected" ]]; then
        echo "$window at $instant: expected $expected seconds, got $actual" >&2
        exit 1
    fi
}

check 01:00-08:00 '2026-12-12 00:59:59Z' 0
check 01:00-08:00 '2026-12-12 01:00:00Z' 25200
check 01:00-08:00 '2026-12-12 07:59:59Z' 1
check 01:00-08:00 '2026-12-12 08:00:00Z' 0
check 22:30-05:00 '2026-12-12 22:30:00Z' 23400
check 22:30-05:00 '2026-12-13 04:59:00Z' 60
check 22:30-05:00 '2026-12-13 05:00:00Z' 0
check 08:09-08:10 '2026-12-12 08:09:10Z' 50

# The London spring transition skips 01:00 and autumn repeats it.
check 01:00-08:00 '2027-03-28 01:00:00Z' 21600
check 01:00-08:00 '2027-10-31 00:00:00Z' 28800
check 01:00-08:00 '2027-10-31 01:00:00Z' 25200

for invalid in '1:00-08:00' '01:60-08:00' '01:00-24:00' '08:00-08:00' 'bad'; do
    if window_remaining "$invalid" 0 2>/dev/null; then
        echo "Accepted invalid window $invalid" >&2
        exit 1
    fi
done
