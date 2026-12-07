#!/usr/bin/env bash
set -euo pipefail

world_directory() {
  local world
  world=$(sed -n 's/^[[:space:]]*level-name[[:space:]]*=[[:space:]]*//p' /data/server.properties | tail -n 1) || return
  world=${world:-world}
  if [[ $world != /* ]]; then
    world=/data/$world
  fi
  printf '%s\n' "$world"
}

world_size() {
  du -s "$1" -- "$2" | cut -f1
}

show_world_info() {
  local world
  world=$(world_directory)
  world_size -h "$world"
  if [[ -f $world/level.dat ]]; then
    stat -c '%Y' -- "$world/level.dat"
  fi
}

export_world_metrics() {
  local metric_file=/metrics/minecraft-world-size-${MINECRAFT_SERVER_NAME:?}.prom
  local temporary= world size delay

  [[ -d /metrics && -w /metrics ]] || {
    printf 'The node_exporter textfile directory must be writable.\n' >&2
    return 1
  }
  trap 'rm -f -- "$metric_file"; if [[ -n $temporary ]]; then rm -f -- "$temporary"; fi' EXIT
  trap 'exit 0' INT TERM

  while true; do
    if world=$(world_directory) && [[ -f $world/level.dat ]] && size=$(world_size -B1 "$world"); then
      temporary=$(mktemp -- "$metric_file.XXXXXX")
      {
        printf '# HELP minecraft_world_size_bytes Disk space occupied by the Minecraft world in bytes.\n'
        printf '# TYPE minecraft_world_size_bytes gauge\n'
        printf 'minecraft_world_size_bytes{server="%s"} %s\n' "$MINECRAFT_SERVER_NAME" "$size"
      } > "$temporary"
      chmod 0644 "$temporary"
      mv -fT -- "$temporary" "$metric_file"
      temporary=
    fi

    delay=300
    if [[ ! -f $metric_file ]]; then
      delay=5
    fi
    sleep "$delay" &
    wait "$!"
  done
}

case ${1:-} in
  info) show_world_info ;;
  metrics) export_world_metrics ;;
  *) exit 2 ;;
esac
