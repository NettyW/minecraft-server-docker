#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'HELP'
Usage: minecraft-server.sh [--server NAME] COMMAND [OPTIONS]
Without --server, use the primary server or the only existing named server.

  start       Start the server and wait until it is ready.
  upgrade     Back up the data, apply configuration, and start the server.
  configure   Save settings for the next start or backup.
  stop        Stop the server gracefully.
  restart     Restart the existing container and wait until it is ready.
  info        Show server status, players, world statistics, and backup schedule.
  logs        Follow the server logs.
  save        Flush the world to disk.
  backup      Archive the server data without interrupting a running server.
  backup-schedule [CRON]  Set or show the backup schedule.
  backup-unschedule       Remove the backup schedule.
  command     Send a Minecraft command, e.g. command "say Hello".
  help        Show this help.

Options for configure, start and upgrade, saved for the selected server:
  --version VERSION          Minecraft version, e.g. 26.3
  --xms SIZE --xmx SIZE       Initial and maximum Java heap, e.g. 1G and 3G
  --port PORT                Host port, or 0 for an automatic port
  --type TYPE                Server type, e.g. VANILLA or FORGE
  --image-tag TAG            itzg image tag, e.g. 2026.11.1-java17
  --forge-version VERSION    Forge loader version
  --uid ID --gid ID          User and group IDs for server data
  --monitoring true|false    Enable or disable Prometheus monitoring for Vanilla
  --telegraf true|false      Use one metrics endpoint (default true when monitoring)
  --telegraf-port PORT       Host port for the combined endpoint, or 0 for automatic
  --metrics-port PORT        Direct Minecraft metrics port with --telegraf false
  --jmx-metrics-port PORT    Direct JVM metrics port with --telegraf false
  --metrics-bind IP          Bind address for published metrics (default 127.0.0.1)
  --world-metrics-dir PATH   node_exporter textfile directory, auto, or off
  --keep-hourly COUNT        Hourly backup intervals to keep
  --keep-daily COUNT         Daily backup intervals to keep
  --keep-weekly COUNT        Weekly backup intervals to keep
  --keep-monthly COUNT       Monthly backup intervals to keep

Example:
  ./minecraft-server.sh --server survival start --version 26.3 --xms 1G --xmx 3G --port 25566
HELP
}

die() {
  printf '%s\n' "$*" >&2
  exit 1
}

validate_world_metrics_dir() {
  [[ $1 == auto || $1 == off || ( $1 == /* && $1 != *$'\n'* && $1 != *$'\r'* ) ]] ||
    die 'World metrics directory must be an absolute path, auto, or off.'
}

server=
if [[ ${1:-} == --server ]]; then
  [[ -n ${2:-} ]] || die 'Missing server name.'
  server=$2
  shift 2
fi

action=${1:-help}
if (( $# > 0 )); then
  shift
fi
if [[ $action == help || $action == --help || $action == -h ]]; then
  usage
  exit 0
fi
if [[ $action == rebuild ]]; then
  action=upgrade
fi

declare -A settings=()
if [[ $action == start || $action == upgrade || $action == configure ]]; then
  while (( $# > 0 )); do
    option=$1
    value=${2:-}
    [[ -n $value ]] || die "Missing value for $option."
    case $option in
      --version) key=MINECRAFT_VERSION ;;
      --xms) key=MINECRAFT_XMS ;;
      --xmx) key=MINECRAFT_XMX ;;
      --port) key=MINECRAFT_PORT ;;
      --type) key=MINECRAFT_TYPE ;;
      --image-tag) key=MINECRAFT_IMAGE_TAG ;;
      --forge-version) key=MINECRAFT_FORGE_VERSION ;;
      --uid) key=MINECRAFT_UID ;;
      --gid) key=MINECRAFT_GID ;;
      --monitoring) key=MINECRAFT_MONITORING ;;
      --telegraf) key=MINECRAFT_TELEGRAF ;;
      --telegraf-port) key=MINECRAFT_TELEGRAF_PORT ;;
      --metrics-port) key=MINECRAFT_METRICS_PORT ;;
      --jmx-metrics-port) key=MINECRAFT_JMX_METRICS_PORT ;;
      --metrics-bind) key=MINECRAFT_METRICS_BIND ;;
      --world-metrics-dir) key=MINECRAFT_WORLD_METRICS_DIR ;;
      --keep-hourly) key=MINECRAFT_BACKUP_KEEP_HOURLY ;;
      --keep-daily) key=MINECRAFT_BACKUP_KEEP_DAILY ;;
      --keep-weekly) key=MINECRAFT_BACKUP_KEEP_WEEKLY ;;
      --keep-monthly) key=MINECRAFT_BACKUP_KEEP_MONTHLY ;;
      *) die "Unknown option: $option" ;;
    esac
    case $option in
      --port|--telegraf-port|--metrics-port|--jmx-metrics-port)
        [[ $value =~ ^(0|[1-9][0-9]{0,4})$ ]] && (( value <= 65535 )) ||
          die 'Port must be between 0 and 65535.'
        ;;
      --monitoring|--telegraf)
        [[ $value == true || $value == false ]] || die "$option must be true or false."
        ;;
      --metrics-bind)
        [[ $value =~ ^[[:xdigit:].:]+$ && ( $value == *.* || $value == *:* ) ]] ||
          die 'Metrics bind address must be an IP address.'
        ;;
      --world-metrics-dir) validate_world_metrics_dir "$value" ;;
      --uid|--gid|--keep-*)
        [[ $value =~ ^[0-9]{1,9}$ ]] || die "Expected a non-negative integer for $option."
        ;;
      --xms|--xmx)
        [[ $value =~ ^[1-9][0-9]*[kKmMgG]?$ ]] || die "Invalid heap size: $value"
        ;;
      *)
        [[ $value =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]] || die "Invalid value for $option."
        ;;
    esac
    settings[$key]=$value
    shift 2
  done
elif [[ $action == backup-schedule ]]; then
  (( $# <= 1 )) || die "Pass the cron expression as a single quoted argument."
elif [[ $action == command ]]; then
  (( $# > 0 )) || die 'Pass a Minecraft command.'
else
  (( $# == 0 )) || die "Unexpected arguments for $action."
fi

find_existing_project() {
  local listed candidate
  local -a candidates

  listed=$(docker ps -a \
    --filter "label=com.docker.compose.project.working_dir=$project_dir" \
    --filter 'label=com.docker.compose.service=minecraft-server' \
    --filter 'label=com.docker.compose.project' \
    --format '{{.Label "com.docker.compose.project"}}' 2>/dev/null | sort -u) || listed=
  if [[ -z $listed ]]; then
    printf '%s\n' "$default_project"
    return
  fi

  mapfile -t candidates <<< "$listed"
  for candidate in "${candidates[@]}"; do
    if [[ $candidate == "$default_project" ]]; then
      printf '%s\n' "$default_project"
      return
    fi
  done

  if (( ${#candidates[@]} == 1 )); then
    printf '%s\n' "${candidates[0]}"
    return
  fi

  die "Several servers exist in this repository (${candidates[*]}). Use --server NAME."
}

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
project_dir=$PWD
default_project=${COMPOSE_PROJECT_NAME:-${project_dir##*/}}
project=${server:-$default_project}
case $action in
  start|upgrade|configure|stop|restart|info|logs|save|backup|backup-schedule|backup-unschedule|command)
    if [[ -z $server && -z ${COMPOSE_PROJECT_NAME:-} ]]; then
      project=$(find_existing_project)
    fi
    ;;
esac
[[ $project =~ ^[a-z0-9][a-z0-9_-]*$ ]] ||
  die 'Use a server name containing lowercase letters, digits, hyphens or underscores.'

settings_dir=$project_dir/.minecraft-server
settings_file=$settings_dir/$project.env
env_files=(--env-file /dev/null)
metrics_profiles=(--profile monitoring --profile world-metrics)

if [[ $project == "$default_project" ]]; then
  if [[ -f .env ]]; then
    env_files=(--env-file .env)
  fi
else
  export MINECRAFT_DATA_DIR=./minecraft-data-$project
  export MINECRAFT_BACKUP_DIR=./minecraft-data-backup-$project
  export MINECRAFT_DEFAULT_PORT=0
  export MINECRAFT_DEFAULT_METRICS_PORT=0
  export MINECRAFT_DEFAULT_JMX_METRICS_PORT=0
  export MINECRAFT_DEFAULT_TELEGRAF_PORT=0
fi

compose() {
  local files=(-f docker-compose.yaml)
  if [[ ${1:-} == --monitoring ]]; then
    files+=(-f docker-compose.monitoring.yaml)
    shift
    if [[ ${1:-} == --telegraf ]]; then
      files+=(-f docker-compose.telegraf.yaml)
      shift
    fi
  fi
  files+=("${env_files[@]}")
  if [[ -f $settings_file ]]; then
    files+=(--env-file "$settings_file")
  fi
  docker compose -p "$project" "${files[@]}" "$@"
}

planned_metrics() (
  local key value environment enabled= type=VANILLA world_metrics_dir= telegraf=true

  for key in "${!settings[@]}"; do
    export "$key=${settings[$key]}"
  done
  environment=$(compose config --environment) || exit 1
  while IFS='=' read -r key value; do
    case $key in
      MINECRAFT_MONITORING) enabled=$value ;;
      MINECRAFT_TELEGRAF) telegraf=${value:-true} ;;
      MINECRAFT_TYPE) type=${value:-VANILLA} ;;
      MINECRAFT_WORLD_METRICS_DIR) world_metrics_dir=$value ;;
    esac
  done <<< "$environment"

  case $enabled in
    true) [[ ${type^^} == VANILLA ]] || die 'Monitoring requires server type VANILLA.' ;;
    false|'') ;;
    *) die 'Monitoring must be true or false.' ;;
  esac
  if [[ -z $world_metrics_dir ]]; then
    world_metrics_dir=off
    if [[ $enabled == true ]]; then
      world_metrics_dir=auto
    fi
  fi
  [[ $telegraf == true || $telegraf == false ]] || die 'Telegraf must be true or false.'
  validate_world_metrics_dir "$world_metrics_dir"
  printf '%s\n' "$enabled" "$world_metrics_dir" "$telegraf"
)

save_settings() {
  local key value temporary

  for key in "${!settings[@]}"; do
    export "$key=${settings[$key]}"
  done

  if [[ ${settings[MINECRAFT_WORLD_METRICS_DIR]+selected} ]]; then
    value=${settings[MINECRAFT_WORLD_METRICS_DIR]}
    settings[MINECRAFT_WORLD_METRICS_DIR]="'${value//\'/\\\'}'"
  fi

  if [[ -f $settings_file ]]; then
    while IFS='=' read -r key value; do
      if [[ -n $key && ! ${settings[$key]+saved} ]]; then
        settings[$key]=$value
      fi
    done < "$settings_file"
  fi

  temporary=$(mktemp "$settings_dir/$project.XXXXXX")
  for key in "${!settings[@]}"; do
    printf '%s=%s\n' "$key" "${settings[$key]}"
  done > "$temporary"
  mv -f -- "$temporary" "$settings_file"
}

run_backup() {
  MINECRAFT_BACKUP_MODE="$1" MINECRAFT_BACKUP_OWNER="$(id -u):$(id -g)" \
    compose run --rm --no-deps -T backup
}

restore_automatic_saves() {
  local backup_status=$1 response attempt
  trap - EXIT
  trap '' HUP INT TERM

  for attempt in 1 2 3; do
    if response=$(compose exec -T minecraft-server timeout 30 rcon-cli -- save-on) &&
      [[ $response == *"Automatic saving is now enabled"* || $response == *"Saving is already turned on"* ]]; then
      printf '%s\n' "$response"
      exit "$backup_status"
    fi
    sleep 1
  done

  die 'Could not re-enable automatic saving. Send save-on to the server through RCON.'
}

online_snapshot() (
  local response
  trap 'restore_automatic_saves "$?"' EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM

  response=$(rcon save-off)
  [[ $response == *"Automatic saving is now disabled"* || $response == *"Saving is already turned off"* ]] ||
    die "Could not pause automatic saving: $response"
  printf '%s\n' "$response"

  response=$(rcon 'save-all flush')
  [[ $response == *"Saved the game"* ]] || die "Could not flush the world: $response"
  printf '%s\n' "$response"
  run_backup online
)

snapshot() {
  local server_state status=0
  server_state=$(compose ps -a --format '{{.State}}' minecraft-server)

  if [[ $1 == manual ]]; then
    case $server_state in
      running) online_snapshot ;;
      ''|created|exited|dead) run_backup offline ;;
      *) die "Cannot back up the server while its state is $server_state." ;;
    esac
    return
  fi

  compose stop minecraft-server
  run_backup offline || status=$?
  if [[ $status != 0 && ( $server_state == running || $server_state == restarting ) ]]; then
    compose up --wait --wait-timeout 300 --no-recreate minecraft-server
  fi
  return "$status"
}

valid_cron_expression() {
  awk '
    NR != 1 || NF != 5 { exit 1 }
    {
      split("0 0 1 1 0", minimum)
      split("59 23 31 12 7", maximum)
      for (field = 1; field <= 5; field++) {
        count = split($field, terms, ",")
        for (term_index = 1; term_index <= count; term_index++) {
          term = terms[term_index]
          if (term !~ /^([*]|[0-9][0-9]?(-[0-9][0-9]?)?)(\/[1-9][0-9]?)?$/) exit 1
          split(term, stride, "/")
          if (stride[1] == "*") continue
          bound_count = split(stride[1], bounds, "-")
          first = bounds[1] + 0
          last = bound_count == 2 ? bounds[2] + 0 : first
          if (first < minimum[field] || last > maximum[field] || first > last) exit 1
        }
      }
    }
  ' <<< "$1"
}

read_crontab() {
  local installed
  if installed=$(LC_ALL=C crontab -l 2>&1); then
    printf '%s\n' "$installed"
  elif [[ $installed != 'no crontab for '* ]]; then
    printf '%s\n' "$installed" >&2
    return 1
  fi
}

backup_schedule_marker() {
  local checksum
  checksum=$(printf '%s\0%s' "$project_dir" "$project" | sha256sum)
  printf '# minecraft-backup:%s\n' "${checksum%% *}"
}

read_backup_schedule() {
  awk -v suffix=" $1" '
    substr($0, length($0) - length(suffix) + 1) == suffix { print $1, $2, $3, $4, $5 }
  '
}

manage_backup_schedule() {
  local schedule=${1:-} installed marker current remaining quoted_script

  if (( $# > 0 )); then
    valid_cron_expression "$schedule" || die 'Pass a five-field cron expression, for example "0 4 * * *".'
    [[ $default_project =~ ^[a-z0-9][a-z0-9_-]*$ ]] || die 'Invalid default Compose project name.'
    [[ $project_dir != *$'\n'* ]] || die 'A cron job cannot use a path containing a newline.'
  fi

  command -v crontab >/dev/null || die 'Install cron on the host to manage backup schedules.'
  if [[ $action == backup-unschedule || -n $schedule ]]; then
    mkdir -p -- "$settings_dir"
    exec {cron_lock}>"$settings_dir/.backup-crontab.lock"
    flock -n "$cron_lock" || die 'Another backup schedule command is already running.'
  fi

  installed=$(read_crontab)
  marker=$(backup_schedule_marker)
  current=$(read_backup_schedule "$marker" <<< "$installed")

  if [[ -z $schedule && ( $action == backup-schedule || -z $current ) ]]; then
    printf '%s\n' "${current:-No backup schedule for $project.}"
    return
  fi

  remaining=$(awk -v suffix=" $marker" '
    substr($0, length($0) - length(suffix) + 1) != suffix
  ' <<< "$installed")
  quoted_script=${project_dir//\'/\'\\\'\'}/minecraft-server.sh
  quoted_script=${quoted_script//%/\\%}

  {
    if [[ -n $remaining ]]; then
      printf '%s\n' "$remaining"
    fi
    if [[ -n $schedule ]]; then
      printf "%s COMPOSE_PROJECT_NAME=%s '%s' --server %s backup %s\n" \
        "$schedule" "$default_project" "$quoted_script" "$project" "$marker"
    fi
  } | crontab -

  if [[ -n $schedule ]]; then
    printf 'Backup schedule for %s is %s\n' "$project" "$schedule"
  else
    printf 'Removed the backup schedule for %s.\n' "$project"
  fi
}

world_storage_info() {
  compose exec -T minecraft-server bash -s -- info < scripts/world-storage.sh
}

query_world_time() {
  local response
  response=$(rcon "$1") || return
  [[ $response =~ $2 ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}"
}

show_monitoring_ports() {
  local address
  if address=$(compose --profile monitoring port telegraf 9273 2>/dev/null) && [[ -n $address ]]; then
    printf 'Prometheus metrics: http://%s/metrics\n' "$address"
  fi
  if address=$(compose --profile monitoring port mc-monitor 8080 2>/dev/null) && [[ -n $address ]]; then
    printf 'Minecraft metrics: http://%s/metrics\n' "$address"
  fi
  if address=$(compose port minecraft-server 9404 2>/dev/null) && [[ -n $address ]]; then
    printf 'JMX metrics: http://%s/metrics\n' "$address"
  fi
}

show_server_info() {
  local storage day ticks minutes save_time schedule
  local -a world=()

  compose ps -a minecraft-server
  if [[ $(compose ps --status running --format '{{.Health}}' minecraft-server) == healthy ]]; then
    rcon list || printf 'Online players: unavailable\n'
    if storage=$(world_storage_info 2>/dev/null); then
      mapfile -t world <<< "$storage"
    fi
    printf 'World size: %s\n' "${world[0]:-unavailable}"

    if ticks=$(query_world_time 'time of minecraft:overworld query time' '^Clock minecraft:overworld is at ([0-9]+) tick\(s\)$' 2>/dev/null); then
      day=$(( ticks / 24000 ))
    else
      day=$(query_world_time 'time query day' '^The time is ([0-9]+)$' 2>/dev/null) || day=unavailable
    fi
    printf 'Minecraft day: %s\n' "$day"
    if ticks=$(query_world_time 'time query gametime' 'time is ([0-9]+)( tick\(s\))?$' 2>/dev/null); then
      minutes=$(( ticks / 1200 ))
      printf 'World play time at 20 TPS: %dd %02dh %02dm\n' \
        "$(( minutes / 1440 ))" "$(( minutes % 1440 / 60 ))" "$(( minutes % 60 ))"
    fi
    if [[ ${world[1]:-} =~ ^[0-9]+$ ]]; then
      save_time=$(date -d "@${world[1]}" '+%Y-%m-%d %H:%M:%S %Z')
      printf 'Last world save (level.dat): %s\n' "$save_time"
    fi
  fi

  show_monitoring_ports
  if schedule=$(read_crontab 2>/dev/null | read_backup_schedule "$(backup_schedule_marker)"); then
    printf 'Backup schedule: %s\n' "${schedule:-not set}"
  else
    printf 'Backup schedule: unavailable\n'
  fi
}

rcon() {
  compose exec -T minecraft-server rcon-cli -- "$@"
}

case $action in
  start|upgrade|configure|stop|restart|backup)
    mkdir -p -- "$settings_dir"
    exec {lock}>"$settings_dir/$project.lock"
    flock -n "$lock" || die 'Another management command is already running.'
    ;;
esac

case $action in
  configure)
    [[ ${settings[*]+selected} ]] || die "Pass at least one setting. See help."
    planned_metrics >/dev/null
    save_settings
    printf "Saved configuration for %s.\n" "$project"
    ;;
  start|upgrade)
    preview=$(planned_metrics)
    mapfile -t metrics_settings <<< "$preview"
    monitoring=${metrics_settings[0]}
    world_metrics_dir=${metrics_settings[1]}
    telegraf=${metrics_settings[2]}
    if [[ $action == upgrade || ${settings[MINECRAFT_VERSION]+selected} ]]; then
      snapshot leave-stopped
    fi
    if [[ ${settings[*]+selected} ]]; then
      save_settings
    fi
    services=(minecraft-server)
    disabled_services=()
    compose_files=()
    if [[ $monitoring == true ]]; then
      compose_files+=(--monitoring)
      services+=(mc-monitor)
    else
      disabled_services+=(mc-monitor)
      if [[ $monitoring == false ]]; then
        export CUSTOM_SERVER_PROPERTIES=enable-jmx-monitoring=false
      fi
    fi
    if [[ $monitoring == true && $telegraf == true ]]; then
      compose_files+=(--telegraf)
      services+=(telegraf)
    else
      disabled_services+=(telegraf)
    fi
    if [[ $world_metrics_dir == auto ]] && detected_dir=$(bash scripts/node-exporter.sh); then
      validate_world_metrics_dir "$detected_dir"
      world_metrics_dir=$detected_dir
      export MINECRAFT_WORLD_METRICS_DIR=$world_metrics_dir
      printf 'World size metrics: node_exporter textfile directory %s\n' "$world_metrics_dir"
    fi
    case $world_metrics_dir in
      off) disabled_services+=(world-metrics) ;;
      auto) ;;
      *) services+=(world-metrics) ;;
    esac

    if [[ $monitoring == true && $telegraf == false ]] &&
      [[ -n $(compose --profile monitoring ps -q telegraf) ]]; then
      compose --profile monitoring stop telegraf
    fi
    compose "${compose_files[@]}" "${metrics_profiles[@]}" up --wait --wait-timeout 300 --remove-orphans "${services[@]}"
    if (( ${#disabled_services[@]} > 0 )) &&
      [[ -n $(compose "${metrics_profiles[@]}" ps -a -q "${disabled_services[@]}") ]]; then
      compose "${metrics_profiles[@]}" rm --stop --force "${disabled_services[@]}"
    fi
    compose port minecraft-server 25565
    show_monitoring_ports
    ;;
  stop) compose "${metrics_profiles[@]}" stop minecraft-server mc-monitor telegraf world-metrics ;;
  restart)
    container_id=$(compose ps -a -q minecraft-server)
    [[ -n $container_id ]] || die 'Server container does not exist. Use start first.'
    services=(minecraft-server)
    for service in mc-monitor telegraf world-metrics; do
      if [[ -n $(compose "${metrics_profiles[@]}" ps -a -q "$service") ]]; then
        services+=("$service")
      fi
    done
    compose "${metrics_profiles[@]}" stop "${services[@]}"
    compose "${metrics_profiles[@]}" up --wait --wait-timeout 300 --no-recreate "${services[@]}"
    ;;
  info) show_server_info ;;
  logs) compose logs --follow minecraft-server ;;
  save) rcon 'save-all flush' ;;
  backup) snapshot manual ;;
  backup-schedule|backup-unschedule) manage_backup_schedule "$@" ;;
  command) rcon "$@" ;;
  *) die "Unknown command: $action. See help." ;;
esac
