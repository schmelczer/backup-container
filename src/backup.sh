#!/bin/bash

set -eo pipefail

: "${ARCHIVE_PREFIX:?Set ARCHIVE_PREFIX to a non-empty archive prefix (e.g. my-host-)}"

KEEP_DAILY=${KEEP_DAILY:-6}
KEEP_WEEKLY=${KEEP_WEEKLY:-3}
KEEP_MONTHLY=${KEEP_MONTHLY:-48}
KEEP_YEARLY=${KEEP_YEARLY:-10}

echo "Starting backup script at $(date)"

# shellcheck source=src/borg-common.sh
source /src/borg-common.sh
archive_prefix=$(borg_literal_prefix archive "$ARCHIVE_PREFIX")
archive_glob=$(borg_literal_prefix glob "$ARCHIVE_PREFIX")

borg_ensure_repository

if [[ -n ${ZFS_DATASET:-} ]]; then
    # shellcheck source=src/zfs-snapshot.sh
    source /src/zfs-snapshot.sh
    create_zfs_snapshot
    remove_snapshot() { zfs destroy "$snapshot"; }
else
    snapshot_root=/snapshot/btrfs-root
    remove_snapshot() { /src/snapshot.sh delete "$snapshot_root"; }
    if [[ -d $snapshot_root ]]; then
        remove_snapshot
    fi
    /src/snapshot.sh create /btrfs-root "$snapshot_root"
fi

cleanup() {
    local status=$?
    cd /
    remove_snapshot || status=1
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

case ${BACKUP_RELATIVE_PATH:-} in
    ''|/*) ;;
    *) echo 'BACKUP_RELATIVE_PATH must start with /.' >&2; exit 1 ;;
esac
IFS= read -r -d '' backup_directory < <(realpath -ez -- "$snapshot_root${BACKUP_RELATIVE_PATH:-}")
if [[ $backup_directory != "$snapshot_root" && $backup_directory != "$snapshot_root/"* ]]; then
    echo 'BACKUP_RELATIVE_PATH must resolve to a directory within the snapshot.' >&2
    exit 1
fi
cd -- "$backup_directory"

borg_wait create --stats \
    --list \
    --filter=AMCE \
    --files-cache=ctime,size,inode \
    --compression=zstd,12 \
    --exclude-from /exclude.conf \
    ::"${archive_prefix}{now:%Y-%m-%dT%H:%M:%S}" .

cd /
trap - EXIT INT TERM
remove_snapshot

borg_wait prune --list --stats \
    --glob-archives="${archive_glob}*" \
    --keep-daily="$KEEP_DAILY" \
    --keep-weekly="$KEEP_WEEKLY" \
    --keep-monthly="$KEEP_MONTHLY" \
    --keep-yearly="$KEEP_YEARLY"

borg_wait compact --threshold=5 --cleanup-commits --verbose
