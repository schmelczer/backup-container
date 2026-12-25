#!/bin/bash

# Run from the primary directory to preserve its archive paths and exclusions.
# Borg 1.4 matches leading ../ components but strips them when storing paths.
create_archive() (
    local root=$1 archive=$2 index=${3:-} directory up path resolved top other pattern
    local file indexed_file="BACKUP_EXCLUDE_FILE_$index"
    local -a paths=(.) patterns=() excludes=() files=("${BACKUP_EXCLUDE_FILE:-/exclude.conf}")

    # Rebuild the list for each target so its extra rules stay local to it.
    if [[ -n $index && -n ${!indexed_file:-} ]]; then
        files+=("${!indexed_file}")
    fi
    for file in "${files[@]}"; do
        if [[ $file != /* || ! -f $file || ! -r $file ]]; then
            printf 'Expected an absolute path to a readable exclusion file: %s\n' "$file" >&2
            return 1
        fi
        excludes+=(--exclude-from "$file")
    done

    case ${BACKUP_RELATIVE_PATH:-} in
        ''|/*) ;;
        *) echo 'BACKUP_RELATIVE_PATH must start with /.' >&2; return 1 ;;
    esac
    if ! IFS= read -r -d '' directory < <(realpath -ez -- "$root${BACKUP_RELATIVE_PATH:-}") ||
        [[ ! -d $directory || ( $directory != "$root" && $directory != "$root/"* ) ]]; then
        echo 'BACKUP_RELATIVE_PATH must resolve to a directory within the snapshot.' >&2
        return 1
    fi
    cd -- "$directory" || return 1

    # Always go back to the snapshot root, even for paths sharing a parent.
    # This keeps the full snapshot-relative name of each additional directory.
    up=$(realpath --relative-to=. -- "$root") || return 1
    while IFS= read -r path; do
        [[ -n $path ]] || continue
        path=${path%/}
        if [[ $path != /* || $path/ == */../* ]] ||
            ! IFS= read -r -d '' resolved < <(realpath -ez -- "$root$path") ||
            [[ $resolved != "$root$path" || ! -d $resolved ]]; then
            printf 'BACKUP_EXTRA_PATHS requires an existing, canonical snapshot directory without symlinks: %s\n' "$path" >&2
            return 1
        fi
        top=${path#/}
        top=${top%%/*}
        if [[ $directory/ == "$resolved/"* || $resolved/ == "$directory/"* || -e $top || -L $top ]]; then
            printf 'Extra path %s overlaps the primary source or its archive names.\n' "$path" >&2
            return 1
        fi
        for other in "${paths[@]:1}"; do
            if [[ $up$path/ == "$other/"* || $other/ == "$up$path/"* ]]; then
                printf 'Overlapping BACKUP_EXTRA_PATHS entry: %s\n' "$path" >&2
                return 1
            fi
        done
        paths+=("$up$path")
    done <<< "${BACKUP_EXTRA_PATHS:-}"

    while IFS= read -r pattern; do
        [[ -n $pattern ]] || continue
        if (( ${#paths[@]} == 1 )); then
            echo 'BACKUP_EXTRA_INCLUDE requires BACKUP_EXTRA_PATHS.' >&2
            return 1
        fi
        case $pattern in
            re:|sh:) echo 'Empty BACKUP_EXTRA_INCLUDE pattern.' >&2; return 1 ;;
            re:*) patterns+=("--pattern=+re:\A(?:\.\./)+(?:${pattern#re:})\Z") ;;
            *)
                pattern=${pattern#sh:}
                if [[ $pattern == /* || /$pattern/ == */../* ]]; then
                    printf 'Expected a snapshot-relative include pattern: %s\n' "$pattern" >&2
                    return 1
                fi
                patterns+=("--pattern=+sh:$up/$pattern")
                ;;
        esac
    done <<< "${BACKUP_EXTRA_INCLUDE:-}"
    if (( ${#patterns[@]} )); then
        # Exclude the rest of the extra trees while still visiting subdirectories.
        patterns+=('--pattern=-pp:..')
    fi

    borg_wait create --stats \
        --list \
        --filter=AMCE \
        --files-cache=ctime,size,inode \
        --compression=zstd,12 \
        "${excludes[@]}" "${patterns[@]}" \
        "$archive" "${paths[@]}"
)
