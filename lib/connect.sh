# shellcheck shell=bash
# Probe the public descriptor without credentials or redirects.

connect_descriptor() {
  local url=$1 response status
  response=$(curl -q -sS --connect-timeout 2 --max-time 4 --max-filesize 65536 \
    --noproxy '*' --proto '=http,https' -w '\n%{http_code}' \
    -- "${url%/}/.well-known/t3/environment") || return 1
  status=${response##*$'\n'}
  if [[ $status != 200 ]]; then
    note "HTTP $status from the T3 environment endpoint"
    return 1
  fi
  python3 -c '
import json, sys

try:
    descriptor = json.load(sys.stdin)
    environment = descriptor["environmentId"]
    version = descriptor["serverVersion"]
    if not all(isinstance(value, str) and value and value.isprintable()
               for value in (environment, version)):
        raise ValueError
except (ValueError, KeyError, TypeError):
    sys.exit("Invalid T3 environment descriptor")
print(environment)
' <<<"${response%$'\n'*}"
}

connect_public_origin_valid() {
  [[ $1 =~ ^https://[a-zA-Z0-9.-]+(:[0-9]+)?/?$ ]]
}

cmd_connect_probe() {
  (($# == 1)) && connect_public_origin_valid "$1" ||
    die "usage: t3ctl connect probe https://HOST"
  command -v curl >/dev/null && command -v python3 >/dev/null ||
    die "T3 Connect probing requires curl and Python 3"
  connect_descriptor "$1" >/dev/null || die "T3 Connect endpoint unreachable or invalid from this device"
  note "T3 Connect endpoint reachable from this device. Sign-in was not checked."
}

connect_verify() {
  local expected_id=${1:-} local_id remote_id
  if ! command -v curl >/dev/null || ! command -v python3 >/dev/null; then
    note "T3 Connect probing requires curl and Python 3"
    return 1
  fi
  if ! local_id=$(connect_descriptor "http://127.0.0.1:$T3_PORT"); then
    note "Local T3 endpoint on port $T3_PORT did not return a valid descriptor"
    return 1
  fi
  if [[ -n $expected_id && $local_id != "$expected_id" ]]; then
    note "Local T3 environment changed during the restart"
    return 1
  fi
  if ! remote_id=$(connect_descriptor "$T3_CONNECT_URL"); then
    note "Local T3 answered, but the public T3 Connect endpoint did not"
    return 1
  fi
  if [[ $remote_id != "$local_id" ]]; then
    note "Public T3 Connect endpoint points to a different environment"
    return 1
  fi
}

connect_report() {
  local detail
  if [[ -z $T3_CONNECT_URL ]]; then
    status_line "T3 Connect" '?' "unchecked (set T3_CONNECT_URL)"
  elif detail=$(connect_verify 2>&1); then
    status_line "T3 Connect" OK "public endpoint reaches this host (sign-in unchecked)"
  else
    status_line "T3 Connect" FAIL "${detail//$'\n'/; }"
    return 1
  fi
}

connect_restart() {
  local group local_id public_id
  [[ -n $T3_CONNECT_URL ]] || die "set T3_CONNECT_URL before running t3ctl connect restart"
  command -v curl >/dev/null && command -v python3 >/dev/null ||
    die "T3 Connect restart requires curl and Python 3"
  user_bus_present && service_is_active || die "$T3_SERVICE is unavailable; run t3ctl status"
  local_id=$(connect_descriptor "http://127.0.0.1:$T3_PORT") ||
    die "local T3 did not answer; run t3ctl status"
  if public_id=$(connect_descriptor "$T3_CONNECT_URL" 2>/dev/null) &&
    [[ $public_id != "$local_id" ]]; then
    die "public T3 Connect endpoint points to a different environment"
  fi
  group=$(run_agent_systemctl show -p ControlGroup --value "$T3_SERVICE") ||
    die "could not read the $T3_SERVICE control group"
  [[ $group == /*/"$T3_SERVICE" ]] || die "unexpected $T3_SERVICE control group"
  note "Restarting the managed T3 Connect tunnel..."
  # Pass the helper over stdin so the agent need not access the operator's clone.
  run_as_agent python3 - "$group" "$START_TIMEOUT_SECONDS" <"$T3CTL_HOME/lib/connect-restart.py" ||
    die "managed tunnel restart failed; run t3ctl logs"
  if ! wait_for "$START_TIMEOUT_SECONDS" connect_verify_restarted "$local_id"; then
    connect_verify "$local_id" || true
    die "tunnel process was replaced, but public reachability did not verify; check t3ctl connect status"
  fi
  status_line "T3 Connect" OK "tunnel replaced and public endpoint reaches this host (sign-in unchecked)"
}

connect_verify_restarted() {
  connect_verify "$1" 2>/dev/null
}

connect_dispatch() {
  (($# == 1)) || die "usage: t3ctl connect status|restart"
  case $1 in
    status) connect_report || return 3 ;;
    restart)
      resolve_agent
      connect_restart
      ;;
    *) die "usage: t3ctl connect status|restart" ;;
  esac
}
