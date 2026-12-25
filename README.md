# My backup container

Create a snapshot of a Btrfs subvolume or a ZFS dataset from a [Docker container](https://www.docker.com/) and robustly back it up to multiple [BorgBackup](https://borgbackup.readthedocs.io/en/stable/index.html) repositories on a schedule.

## Quick start

1. Review and modify the [docker-compose.yml](docker-compose.yml) file to set your environment variables as needed
2. Customise the [exclude.conf](config/exclude.conf) according to your requirements
3. Build the updated image with `docker build -t ghcr.io/schmelczer/backup-container:latest .`, then run `docker compose up -d`

## Background

Over the past 2 years, this backup setup has enabled me to successfully restore all my data after incidents. This is all thanks to the excellent backup tool called BorgBackup. The scripts in this repository serve as an opinionated thin wrapper around it. The Docker image provided can be used directly in various self-hosting setups. It's designed to be a simple and effective tool for those looking to establish a reliable backup system, saving time and avoiding common pitfalls.

## Features

- **Snapshotting**: Takes a snapshot of a Btrfs subvolume or a ZFS dataset to preserve its file state during backups. Nested subvolume contents are omitted and reported in informational logs.
  > I self-host multiple databases and this is the most feasible way of avoiding data corruption.
- **Scheduled Backups**: Automates backups according to a defined schedule.
- **Log Rotation**: Maintains weekly logs of all backup activities.
- **Multi-Repository Backups**: Backs up to multiple BorgBackup repositories sequentially.
- **Healthcheck**: Reports failed backups and checks the age of the last successful backup.

### Multi-target backups

Set the required `ARCHIVE_PREFIX` environment variable to a non-empty prefix shared by all backup targets. Include any separator in the value: `ARCHIVE_PREFIX=my-host-` creates archives named `my-host-{now:%Y-%m-%dT%H:%M:%S}`. The prefix is literal: glob characters and braces are escaped before passing it to Borg. Retention rules only apply to names beginning with that literal prefix. To continue pruning existing archives, set the prefix to their previous hostname followed by `-`.

To adhere to the [3-2-1 backup rule](https://en.wikipedia.org/wiki/Backup) without disk-level redundancy, you can configure backups to multiple destinations. For example, backups can be sent to [rsync.net](https://www.rsync.net/products/borg.html) and a local HDD.

The [`docker-compose.yml`](docker-compose.yml) file demonstrates how to set up multiple backup targets using environment variables such as `BORG_REPO_0`, `BORG_REPO_1`, `BORG_PASSPHRASE_0`, `BORG_PASSPHRASE_1`, and so forth. The backup script sequentially handles each repository defined by the environment variables, ensuring your source volume is backed up across all specified targets.

Missing repositories are initialized automatically. Existing directories, both local (including the `/local-backup` bind mount) and over SSH, are initialized only after Borg confirms that they are empty (including hidden files). Invalid or inaccessible repositories are rejected.

The backup script first takes `BORG_REPO_0` and the corresponding env vars and sets up the [`BORG_REPO`](https://borgbackup.readthedocs.io/en/stable/usage/general.html#repository-urls), `BORG_REMOTE_PATH`, and `BORG_PASSPHRASE` environment variables for `borg`. Once the backup finished (successfully or otherwise), the script checks whether `BORG_REPO_1` exists, if so, it sets `BORG_REPO` and the other env vars to their expected values and backs up again. The script keeps going to `BORG_REPO_2`, `BORG_REPO_3` and so on as long as these are set. It then checks each repository with the corresponding environment before starting the next backup cycle.

Thus, the following sets of environment variables are valid for multi-target backups:

- ```sh
    - ARCHIVE_PREFIX=my-host-
    - BORG_PASSPHRASE=$PASSWORD
    - BORG_REPO=/local-backup
  ```

  > This just backs up to a local repository

- ```sh
    - ARCHIVE_PREFIX=my-host-
    - BORG_PASSPHRASE_0=$PASSWORD
    - BORG_REPO_0=/local-backup
  ```

  > This just backs up to a local repository

- ```sh
    - ARCHIVE_PREFIX=my-host-
    - BORG_PASSPHRASE_0=$PASSWORD
    - BORG_REPO_0=/local-backup

    - BORG_PASSPHRASE_1=$PASSWORD2
    - BORG_REPO_1=/local-backup2
  ```

  > This backs up to two different local repositories

- ```sh
    - ARCHIVE_PREFIX=my-host-
    - BORG_PASSPHRASE_0=$PASSWORD
    - BORG_REMOTE_PATH_0=borg1
    - BORG_REPO_0=my-username@my-username.rsync.net:~/backup

    - BORG_PASSPHRASE_1=$PASSWORD
    - BORG_REPO_1=/local-backup
  ```

  > This first back up to a remote repository, then to a local one

### Exclusion files

`BACKUP_EXCLUDE_FILE` sets the common Borg exclusion file for a container. It defaults to `/exclude.conf` and works with both `BORG_REPO` and numbered repositories. Each numbered target can add one more file with `BACKUP_EXCLUDE_FILE_N`, using the same index as `BORG_REPO_N`. Other targets keep the common rules alone. Supply absolute paths to readable files inside the container. If a configured file is missing or invalid, that backup fails.

For example, add these settings to a service with targets 0 and 1 to omit a build tree only from target 0.

```yaml
environment:
  BACKUP_EXCLUDE_FILE: /rules/common.conf
  BACKUP_EXCLUDE_FILE_0: /rules/remote.conf
volumes:
  - ./common.conf:/rules/common.conf:ro
  - ./remote.conf:/rules/remote.conf:ro
```

Put `pp:projects/build` in `remote.conf` to match that directory and its descendants. Paths are relative to the archive root. Changing these files affects future archives only.

### Sharing repositories

Multiple containers can back up different sources to the same repository, using distinct, non-overlapping `ARCHIVE_PREFIX` values and separate cache and snapshot directories. Borg 1.4 serializes writes with repository locks. Each Borg command waits indefinitely for a repository or cache lock, with no maximum wait setting. Because Borg 1.4's CLI requires a finite wait per attempt, the wrapper retries lock timeouts every 60 seconds until the lock becomes available. Remote connection failures also retry indefinitely, pausing 60 seconds between attempts. Other failures stop that target and are reflected in container health.

Each service must have its own persistent cache volume, used only by that container. Stop the previous container and any manual Borg commands using its cache before starting a replacement. Startup sets a stable `BORG_HOST_ID` from `ARCHIVE_PREFIX`, unless explicitly configured, and removes leftover client-cache locks. Cached data, transaction files and repository locks are preserved. An explicit `BORG_HOST_ID` must be unique per service.

### Daily backup window

Set `BACKUP_WINDOW=01:00-08:00` to run backups and repository checks from 01:00 until 08:00 in the container's `TZ`. Use two distinct 24-hour times in `HH:MM-HH:MM` format. A window such as `22:30-05:00` crosses midnight. Leave the variable unset or empty to run continuously. Invalid windows stop the scheduler.

The scheduler follows local time through daylight saving changes and keeps the existing `SLEEP_TIME` cadence inside the window. It reserves the final 30 seconds for shutdown, signalling any active round to stop. An interrupted backup does not count as a completed round. The next window starts a fresh round. Allow enough time for all repositories and checks to finish, and set `MAX_BACKUP_AGE_SECONDS` to cover the gap between successful rounds.

### Checks between backups

`SLEEP_TIME` (default `1h`) is the minimum interval from the end of a backup round to the start of the next one. Repository checks share this time budget equally. If checks finish early, the wrapper sleeps for the remaining interval; checks and lock waits that exceed the budget add no further sleep. Durations may use `s`, `m`, `h`, or `d`, including fractions such as `1.5h`. The duration must be between 1 and 2147483647 seconds and allow at least one whole second per repository. The image includes timezone data, so `TZ` controls archive timestamps and Borg's retention-day boundaries.

After attempting every backup target, the wrapper runs `borg check --repository-only --max-duration=SECONDS --info` on each configured repository, including targets whose backup failed. Checks use the same credentials, remote executable and indefinite retries for lock contention and remote connection failures as backups. They do not initialize, repair, prune or compact repositories. Other check warnings or errors immediately stop the cycle and the scheduler with Borg's nonzero exit status; later targets are not checked in that cycle.

Borg resumes partial checks from the last segment checked. These checks inspect segment checksums; they do not verify repository indexes, archive metadata or cryptographic data integrity, and do not replace periodic full checks. See [Borg's partial-check documentation](https://borgbackup.readthedocs.io/en/1.4.0/usage/check.html).

### ZFS backups

Set `ZFS_DATASET` to the dataset name to enable ZFS snapshots. Btrfs is the default when this variable is unset. Bind the dataset at its absolute host mountpoint with read-only access and slave mount propagation so the container can read snapshots mounted by the host. The host mount must support propagation. A snapshot covers one dataset. Configure a separate job for each child dataset you need to archive.

For a dataset named `tank/media` mounted at `/media`, use these service settings with the existing Borg repository, cache and health volume configuration.

```yaml
environment:
  ZFS_DATASET: tank/media
  BACKUP_RELATIVE_PATH: /photos
volumes:
  - /media:/media:ro,rslave
devices:
  - /dev/zfs:/dev/zfs
cap_add:
  - SYS_ADMIN
```

Use a dedicated persistent `/health` volume per job. It stores the job ID used to recover its temporary ZFS snapshot after an interruption. Borg archives the contents of the selected directory with the same paths and retention settings used for Btrfs.

### Snapshot coverage and exclusions

Mount a Btrfs subvolume at `/btrfs-root`, and a writable directory on the same Btrfs filesystem at `/snapshot`. The backup takes a snapshot of the source subvolume. [Btrfs snapshots are not recursive](https://btrfs.readthedocs.io/en/latest/btrfs-subvolume.html#nested-subvolumes): nested subvolumes appear as empty placeholders, and their contents are not backed up. Nested subvolumes and Btrfs subvolumes mounted below the source are reported as informational messages and do not prevent the backup from continuing. Configure separate backups for any subvolume contents you need to preserve.

Mounted contents, including non-Btrfs mounts and bind mounts, are outside snapshot coverage: the snapshot retains the underlying source directory, without the mounted contents. To include that data, back up the subvolume or filesystem containing it. Failures to inspect the source or create its snapshot still fail the backup. Cleanup deletes the temporary snapshot.

Set `BACKUP_RELATIVE_PATH=/path/within/source` to select a directory within the snapshot. It must resolve inside that snapshot; paths that escape through `..` or symlinks fail the backup. The default exclusion file contains patterns for `node_modules`, `.venv`, and `__pycache__` at both the backup root and deeper levels. These exclusions apply to Borg after snapshot creation. Mount [exclusion files](#exclusion-files) to customize the rules without rebuilding the image.

### Additional directories in the same snapshot

Use `BACKUP_EXTRA_PATHS` to add directories alongside `BACKUP_RELATIVE_PATH` on Btrfs or ZFS. Enter one absolute path per line, starting at the snapshot root. Borg stores the contents of the primary directory at the archive root as usual. Extra directories keep their snapshot-relative names.

For example, these settings keep the original motion clips in an Immich video cache. A photo under `/immich/media` restores under `media/`, and its clip restores under `immich-caches/encoded-video/`. Both come from the same snapshot, even when the library contains an absolute symlink to the live cache.

```yaml
environment:
  BACKUP_RELATIVE_PATH: /immich
  BACKUP_EXTRA_PATHS: /immich-caches/encoded-video
  BACKUP_EXTRA_INCLUDE: 're:immich-caches/encoded-video/[0-9a-f-]{36}/[0-9a-f]{2}/[0-9a-f]{2}/[0-9a-f-]{36}-MP[.]mp4'
```

By default Borg backs up each extra directory in full, subject to the configured exclusion files. Set `BACKUP_EXTRA_INCLUDE` to select only matching paths across the extra directories. Enter one pattern per line, relative to the snapshot root without a leading slash. Use Borg shell patterns such as `photos/**/*.jpg` or prefix a full-path regular expression with `re:`. The container anchors the expression at both ends. The primary directory keeps its usual exclusions. Exclusions are processed before the extra include patterns.

Extra directories must exist and contain no symlink components in the configured path. They cannot overlap one another or the primary directory. Each extra path's first component must also be unused at the top level of the primary directory to avoid conflicting restore paths. Invalid paths fail the backup before archive creation.

### Healthcheck

The container is healthy when no backup or repository-check failure is recorded and its last successful cycle is less than `MAX_BACKUP_AGE_SECONDS` old (default: `86400`, or one day). All configured targets must succeed. Set this to a positive integer that allows enough time for backups, checks, lock waits and the configured sleep interval.

Before the first successful backup, the same limit provides a startup grace period, which ends immediately on a failed target or invalid configuration. A failure makes health checks fail even if a previous success or the startup timestamp is recent. Docker marks the container unhealthy after its configured healthcheck retries. The backup failure marker persists in `/health` across restarts and retries and is cleared only after all backups and scheduled checks succeed. Only then is the completion timestamp updated.

Remote connection retries and lock waits do not create failure markers or refresh the timestamp. Health turns unhealthy once the last successful cycle (or the startup grace period) reaches `MAX_BACKUP_AGE_SECONDS`, while retries continue. Once every backup and check succeeds, health recovers automatically.

Other repository-check failures create `/health/check_failed`. While it exists, the wrapper refuses to start any backups or checks, including after Docker restarts the container. This prevents a later partial check from skipping a damaged segment and hiding the failure. Investigate the failure and complete full checks of the configured repositories before manually removing this marker from that container's health volume. Scheduled checks never clear it automatically.

## Repository layout

- src
  - [backup.sh](src/backup.sh): Creates a new BorgBackup repository if none exists, takes a snapshot of the configured source, performs the backup, and prunes old backups.
  - [backup-wrapper.sh](src/backup-wrapper.sh): Backs up all configured targets, then performs time-limited repository checks.
  - [archive.sh](src/archive.sh) selects the primary and extra snapshot directories and creates the archive.
  - [borg-common.sh](src/borg-common.sh): Shares Borg SSH settings and indefinite retries for locks and remote connection failures between backups and checks.
  - [startup.sh](src/startup.sh): Sets a stable Borg identity and clears orphaned locks in the container's dedicated cache before starting the scheduler.
  - [snapshot.sh](src/snapshot.sh): Reports omitted subvolumes, creates the source snapshot, and deletes it after backup.
  - [interval.sh](src/interval.sh): Validates durations and waits for the unused check interval using system uptime, with 10 ms resolution.
  - [schedule.sh](src/schedule.sh): Manages and logs the operation of backup-wrapper.sh and runs it in a continuous loop.
- config
  - [exclude.conf](config/exclude.conf): Exclude list for `borg`. Files matching these patterns won't be backed up.
  - [ssh_config](config/ssh_config): SSH config for improving remote backup robustness.

## Related resources

- Learn how to install Debian with BTRFS in this helpful [video tutorial](https://www.youtube.com/watch?v=MoWApyUb5w8). Note that a BTRFS disk can also be created post-installation.
- [rsync.net](https://www.rsync.net/products/borg.html) offers a special discount for BorgBackup users: [BorgBackup at rsync.net](https://www.rsync.net/products/borg.html).
- Explore detailed BorgBackup documentation and demos: [BorgBackup Documentation](https://www.borgbackup.org/demo.html), including a comprehensive guide on [`borg create`](https://borgbackup.readthedocs.io/en/stable/usage/create.html#description).

## Development

Check the shell scripts locally:

```sh
shellcheck src/*.sh tests/*.sh
bash tests/window.sh
bash tests/archive.sh  # Requires Borg 1.4 and uses a temporary local repository.
```

Create a new tag:

```sh
export TAG=vX.X.X
git tag -a $TAG -m "Release $TAG"
git push origin $TAG
```
