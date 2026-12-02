#!/usr/bin/env bash
set -euo pipefail

export LC_ALL=C

prune_backups() {
  local new_archive=$1
  local index candidate timestamp week tier bucket keep
  local -a archives
  local -A selected=() counts=([hourly]=0 [daily]=0 [weekly]=0 [monthly]=0)
  local -A intervals=()
  local name_pattern='^minecraft-([0-9]{4})([0-9]{2})([0-9]{2})T([0-9]{2})([0-9]{2})([0-9]{2})Z-[[:alnum:]]{6}\.tar\.gz$'

  if (( limits[hourly] + limits[daily] + limits[weekly] + limits[monthly] == 0 )); then
    return
  fi

  shopt -s nullglob
  archives=(/backup/minecraft-*.tar.gz)
  for (( index=${#archives[@]} - 1; index >= 0; index-- )); do
    candidate=${archives[index]}
    [[ -f $candidate && ! -L $candidate && ${candidate##*/} =~ $name_pattern ]] || continue

    timestamp="${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]} ${BASH_REMATCH[4]}:${BASH_REMATCH[5]}:${BASH_REMATCH[6]}"
    week=$(date -u -d "$timestamp" +%G-W%V 2>/dev/null) || continue
    intervals[hourly]=${timestamp:0:13}
    intervals[daily]=${timestamp:0:10}
    intervals[weekly]=$week
    intervals[monthly]=${timestamp:0:7}

    keep=0
    for tier in hourly daily weekly monthly; do
      bucket="$tier:${intervals[$tier]}"
      if [[ ${selected[$bucket]+kept} ]] || (( counts[$tier] >= limits[$tier] )); then
        continue
      fi
      selected[$bucket]=1
      counts[$tier]=$(( counts[$tier] + 1 ))
      keep=1
    done

    if (( keep == 0 )) && [[ $candidate != "$new_archive" ]]; then
      rm -- "$candidate"
      printf 'Expired backup removed: %s\n' "${candidate##*/}"
    fi
  done
}

declare -A limits=()
for tier in hourly daily weekly monthly; do
  variable=BACKUP_KEEP_${tier^^}
  value=${!variable}
  if [[ ! $value =~ ^[0-9]{1,9}$ ]]; then
    printf '%s must be a non-negative integer of up to nine digits.\n' "$variable" >&2
    exit 1
  fi
  limits[$tier]=$(( 10#$value ))
done

entries=$(ls -A /data)
if [[ -z "$entries" ]]; then
  echo "No server files to back up."
  exit 0
fi

umask 077
staging=$(mktemp "/backup/minecraft-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXX")
trap 'rm -f -- "$staging"' EXIT
tar_options=()
if [[ $BACKUP_MODE == online ]]; then
  tar_options+=(--exclude=./logs --exclude=./crash-reports --exclude="*.tmp")
fi
tar -C /data -czf "$staging" "${tar_options[@]}" .
chown "$BACKUP_OWNER" "$staging"
archive=$staging.tar.gz
mv -- "$staging" "$archive"
printf 'Backup created: %s/%s\n' "$BACKUP_DIRECTORY" "${archive##*/}"

prune_backups "$archive"
