#!/bin/bash

# Called from backup.sh with errexit enabled. Each job has a persistent /health
# volume. Its random ID ties leftover snapshots to that job across restarts.
zfs_mount_propagates() {
    local root path options _ignored
    while read -r _ignored _ignored _ignored root path _ignored options; do
        printf -v path '%b' "$path"
        if [[ $root == / && $path == "$1" && " $options " =~ [[:space:]](master|shared):[0-9]+[[:space:]] ]]; then
            return 0
        fi
    done < /proc/self/mountinfo
    return 1
}

create_zfs_snapshot() {
    local mountpoint job_id id_file=/health/zfs-snapshot-id
    local property=org.borgbackup:job

    exec 9>/health/zfs-snapshot.lock
    flock -x 9
    if [[ ! -e $id_file ]]; then
        cat /proc/sys/kernel/random/uuid > "$id_file.tmp"
        mv -fT -- "$id_file.tmp" "$id_file"
    fi
    read -r job_id < "$id_file"
    if [[ ! $job_id =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]]; then
        echo "Invalid ZFS backup job ID in $id_file." >&2
        return 1
    fi

    mountpoint=$(zfs get -H -o value mountpoint "$ZFS_DATASET")
    if [[ $mountpoint != /* || $(df --output=source -- "$mountpoint" | tail -n 1) != "$ZFS_DATASET" ]] || ! zfs_mount_propagates "$mountpoint"; then
        echo "Bind the ZFS dataset $ZFS_DATASET at its host mountpoint with ro,rslave." >&2
        return 1
    fi

    snapshot="$ZFS_DATASET@borg-backup-$job_id"
    # Used by backup.sh for archive path validation.
    # shellcheck disable=SC2034
    snapshot_root="${mountpoint%/}/.zfs/snapshot/${snapshot#*@}"
    if zfs list -H -t snapshot "$snapshot" >/dev/null 2>&1; then
        if [[ $(zfs get -H -s local -o value "$property" "$snapshot") != "$job_id" ]]; then
            echo "Refusing to delete a snapshot owned by another job: $snapshot" >&2
            return 1
        fi
        zfs destroy "$snapshot"
    fi
    zfs snapshot -o "$property=$job_id" "$snapshot"
}
