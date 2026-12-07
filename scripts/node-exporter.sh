#!/usr/bin/env bash
set -euo pipefail
umask 022

fail() {
  printf 'World size metrics: %s\n' "$*" >&2
  exit 1
}

read_exporter_flags() {
  local pid arg index default_collectors=true
  local -a arguments=()

  pid=$(systemctl show --property MainPID --value "$unit") || return
  [[ $pid =~ ^[1-9][0-9]*$ ]] || return 1
  mapfile -d '' -t arguments 2>/dev/null < "/proc/$pid/cmdline" || return
  exporter_command=${arguments[0]:-}
  case ${exporter_command##*/} in
    node_exporter|prometheus-node-exporter) ;;
    *) return 1 ;;
  esac

  textfile_dir=
  explicit_textfile=
  for (( index=1; index<${#arguments[@]}; index++ )); do
    arg=${arguments[index]}
    case $arg in
      --collector.textfile.directory=*) textfile_dir=${arg#*=} ;;
      --collector.textfile.directory)
        index=$(( index + 1 ))
        textfile_dir=${arguments[index]:-}
        ;;
      --collector.disable-defaults|--collector.disable-defaults=true) default_collectors=false ;;
      --collector.textfile|--collector.textfile=true) explicit_textfile=true ;;
      --no-collector.textfile|--collector.textfile=false) explicit_textfile=false ;;
    esac
  done
  textfile_enabled=${explicit_textfile:-$default_collectors}
}

effective_exec_start() {
  systemctl cat --no-pager "$unit" | awk '
    /^[[:space:]]*\[/ { service = ($0 ~ /^[[:space:]]*\[Service\][[:space:]]*$/) }
    service && /^[[:space:]]*ExecStart[[:space:]]*=/ {
      line = $0
      sub(/^[[:space:]]*ExecStart[[:space:]]*=[[:space:]]*/, "", line)
      sub(/[[:space:]]+$/, "", line)
      if (line ~ /\\$/) unsupported = 1
      if (line == "") { count = 0; next }
      command = line
      count++
    }
    END {
      if (unsupported || count != 1) exit 1
      print command
    }
  '
}

install_textfile_dropin() (
  exec_start=$(effective_exec_start) || fail "Could not read a single ExecStart for $unit. Set --world-metrics-dir manually."
  executable=${exec_start%%[[:space:]]*}
  [[ $executable == /* && $executable == "$exporter_command" ]] ||
    fail "Unsupported ExecStart for $unit. Set --world-metrics-dir manually."

  dropin_dir=/etc/systemd/system/$unit.d
  dropin=$dropin_dir/90-minecraft-textfile.conf
  mkdir -p -- "$dropin_dir"
  temporary=$(mktemp -- "$dropin_dir/.minecraft-textfile.XXXXXX")
  committed=false
  trap '
    if [[ $committed == false && $dropin -ef $temporary ]]; then
      rm -f -- "$dropin"
      if ! systemctl daemon-reload >&2 || ! {
        systemctl reset-failed "$unit" >&2 || :
        systemctl restart "$unit" >&2
      }; then
        printf "World size metrics: could not restart %s after restoring its configuration.\n" "$unit" >&2
      fi
    fi
    rm -f -- "$temporary"
  ' EXIT
  trap 'exit 1' INT TERM

  if [[ $textfile_enabled == false ]]; then
    exec_start+=' --collector.textfile'
  fi
  if [[ -z $textfile_dir ]]; then
    exec_start+=" --collector.textfile.directory=$directory"
  fi
  printf '[Service]\nExecStart=\nExecStart=%s\n' "$exec_start" > "$temporary"
  chmod 0644 "$temporary"
  ln -T -- "$temporary" "$dropin" || fail "Could not create $dropin."
  systemctl daemon-reload >&2 && systemctl restart "$unit" >&2 ||
    fail "Could not restart $unit with the new configuration."

  for (( attempt=0; attempt<20; attempt++ )); do
    sleep 0.25
    if systemctl is-active --quiet "$unit" && read_exporter_flags &&
      [[ $textfile_enabled == true && $textfile_dir == "$directory" ]]; then
      committed=true
      printf 'Enabled the textfile collector for %s.\n' "$unit" >&2
      return 0
    fi
  done
  fail "Could not verify the textfile collector after restarting $unit."
)

command -v systemctl >/dev/null || fail 'systemd is unavailable. Set --world-metrics-dir manually.'
if (( EUID == 0 )); then
  exec {lock}>/run/minecraft-node-exporter.lock
  flock -w 10 "$lock" || fail 'Another command is configuring node_exporter.'
fi

unit=
active_pid=
for candidate in node_exporter.service prometheus-node-exporter.service; do
  if systemctl is-active --quiet "$candidate" 2>/dev/null; then
    candidate_pid=$(systemctl show --property MainPID --value "$candidate")
    if [[ -n $unit && $candidate_pid != "$active_pid" ]]; then
      fail 'Multiple node_exporter services are active. Set --world-metrics-dir manually.'
    fi
    unit=$candidate
    active_pid=$candidate_pid
  fi
done
[[ -n $unit ]] || fail 'No active systemd node_exporter service found. Set --world-metrics-dir manually.'
read_exporter_flags || fail "Could not read the running command of $unit."
[[ $explicit_textfile != false ]] ||
  fail 'The textfile collector is explicitly disabled in node_exporter.'

directory=${textfile_dir:-/var/lib/node_exporter/textfile_collector}
[[ $directory == /* && $directory != *$'\n'* && $directory != *$'\r'* ]] ||
  fail 'Node Exporter needs an absolute textfile directory for automatic discovery.'
if [[ -n $textfile_dir && $textfile_enabled == true && -d $directory ]]; then
  printf '%s\n' "$directory"
  exit 0
fi

(( EUID == 0 )) || fail "Run as root to configure $unit, or set --world-metrics-dir manually."
mkdir -p -- "$directory"
if [[ -z $textfile_dir || $textfile_enabled == false ]]; then
  install_textfile_dropin
fi
printf '%s\n' "$directory"
