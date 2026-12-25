#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck source=src/borg-common.sh
source src/borg-common.sh
# shellcheck source=src/archive.sh
source src/archive.sh

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export BORG_BASE_DIR="$tmp/borg" BORG_REPO="$tmp/repo" BORG_CACHE_DIR="$tmp/cache"
export LC_ALL=C
borg init --encryption=none
snapshot="$tmp/snapshot"
export BACKUP_EXCLUDE_FILE="$tmp/exclude.conf"
printf '%s\n' encoded-video thumbs 'sh:**/ignored' > "$BACKUP_EXCLUDE_FILE"
unset BACKUP_RELATIVE_PATH BACKUP_EXTRA_PATHS BACKUP_EXTRA_INCLUDE

# Compare exact archive names, including parent directories and symlinks.
check_archive() {
    local name=$1
    shift
    sort > "$tmp/expected"
    if ! create_archive "$snapshot" "::$name" "$@" > "$tmp/log" 2>&1; then
        cat "$tmp/log" >&2
        exit 1
    fi
    borg list --short "::$name" | sort > "$tmp/actual"
    diff -u "$tmp/expected" "$tmp/actual"
}

reject() {
    if create_archive "$snapshot" ::rejected "${2:-}" > "$tmp/log" 2>&1; then
        echo "Accepted invalid configuration: $1" >&2
        exit 1
    fi
}

mkdir -p "$snapshot/immich/media"
touch "$snapshot/immich/media/photo.jpg" "$snapshot/immich/media/ignored"
check_archive default <<'LIST'
.
immich
immich/media
immich/media/photo.jpg
LIST

# A target-specific file adds to the common file without affecting the next target.
export BACKUP_EXCLUDE_FILE_0="$tmp/remote rules.conf"
unset BACKUP_EXCLUDE_FILE_1
printf '%s\n' 'pp:immich/media' > "$BACKUP_EXCLUDE_FILE_0"
mkdir "$snapshot/immich/media-other"
touch "$snapshot/immich/media-other/ignored"
check_archive restricted 0 <<'LIST'
.
immich
immich/media-other
LIST
check_archive normal 1 <<'LIST'
.
immich
immich/media
immich/media-other
immich/media/photo.jpg
LIST
BACKUP_EXCLUDE_FILE_0="$tmp/missing" reject 'missing target exclusion file' 0
BACKUP_EXCLUDE_FILE_0="$tmp" reject 'target exclusion file is a directory' 0
BACKUP_EXCLUDE_FILE=relative reject 'relative common exclusion file'
BACKUP_EXCLUDE_FILE="$tmp/missing" reject 'missing common exclusion file'
rm "$snapshot/immich/media-other/ignored"
rmdir "$snapshot/immich/media-other"

BACKUP_RELATIVE_PATH=/immich
cache=immich-caches/encoded-video
uuid=01234567-89ab-cdef-0123-456789abcdef
dir="$cache/$uuid/01/23"
clip="$dir/$uuid-MP.mp4"
mkdir -p "$snapshot/$dir" "$tmp/live" "$snapshot/notes and files"
ln -s "$tmp/live" "$snapshot/immich/media/encoded-video"
printf 'live' > "$tmp/live/$uuid-MP.mp4"
printf 'snapshot' > "$snapshot/$clip"
touch "$snapshot/$dir/$uuid.mp4" "$snapshot/$dir/unrelated-MP.mp4" "$snapshot/notes and files/read me"
check_archive primary <<'LIST'
.
media
media/photo.jpg
media/encoded-video
LIST

BACKUP_EXTRA_PATHS="/$cache"
BACKUP_EXTRA_INCLUDE='re:immich-caches/encoded-video/[0-9a-f-]{36}/[0-9a-f]{2}/[0-9a-f]{2}/[0-9a-f-]{36}-MP[.]mp4'
check_archive motion <<LIST
.
media
media/photo.jpg
media/encoded-video
$clip
LIST
mkdir "$tmp/restore"
(cd "$tmp/restore" && borg extract ::motion)
cmp "$tmp/restore/$clip" "$snapshot/$clip"
[[ $(readlink "$tmp/restore/media/encoded-video") == "$tmp/live" ]]

# Multiple extra directories, including a sibling of a nested primary source.
BACKUP_RELATIVE_PATH=/immich/media
mkdir -p "$snapshot/immich/misc/deep"
touch "$snapshot/immich/misc/deep/one.txt" "$snapshot/immich/misc/deep/two.bin" "$snapshot/immich/misc/ignored"
BACKUP_EXTRA_PATHS=$'/immich/misc/\n/notes and files\n'
BACKUP_EXTRA_INCLUDE=$'immich/misc/**/*.txt\nsh:notes and files/read ?e\n**/ignored\n'
check_archive filtered <<'LIST'
.
photo.jpg
immich/misc/deep/one.txt
notes and files/read me
LIST

unset BACKUP_EXTRA_INCLUDE
check_archive unfiltered <<'LIST'
.
photo.jpg
immich/misc
immich/misc/deep
immich/misc/deep/one.txt
immich/misc/deep/two.bin
notes and files
notes and files/read me
LIST

ln -s "$tmp" "$snapshot/outside"
ln -s "$snapshot/immich" "$snapshot/inside"
mkdir "$snapshot/encoded-video"
for path in relative /absent /../live /outside/live /inside/misc /immich /immich/media /encoded-video \
    /immich/media/photo.jpg $'/immich/misc\n/immich/misc/deep'; do
    BACKUP_EXTRA_PATHS="$path" reject "$path"
done
BACKUP_EXTRA_INCLUDE=../ignored reject 'parent in glob'
BACKUP_EXTRA_INCLUDE='re:[' reject 'invalid regex'
BACKUP_EXTRA_PATHS='' BACKUP_EXTRA_INCLUDE='**' reject 'include without extras'
BACKUP_RELATIVE_PATH=/outside/live reject 'primary symlink escape'
