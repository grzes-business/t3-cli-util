#!/usr/bin/env bash
# Public and loopback probes use fixture responses. Restart orchestration tests
# exercise the shell command with the Linux-specific process helper stubbed.
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

MOCK="$T/mockbin"
export MOCK
mkdir "$MOCK"
cat >"$MOCK/curl" <<'MOCK_CURL'
#!/usr/bin/env bash
for arg; do :; done
case $arg in
  http://127.0.0.1:3773/.well-known/t3/environment) cat "$MOCK/local" ;;
  https://connect.example.test/.well-known/t3/environment) cat "$MOCK/public" ;;
  *) exit 2 ;;
esac
MOCK_CURL
chmod +x "$MOCK/curl"
export PATH="$MOCK:$PATH"

# shellcheck source=../lib/common.sh
source "$T3CTL_REPO/lib/common.sh"
# shellcheck source=../lib/service.sh
source "$T3CTL_REPO/lib/service.sh"
# shellcheck source=../lib/connect.sh
source "$T3CTL_REPO/lib/connect.sh"

T3CTL_HOME=$T3CTL_REPO
T3_CONNECT_URL=https://connect.example.test
T3_SERVICE=t3code.service
T3_PORT=3773
START_TIMEOUT_SECONDS=0

fixture() {
  printf '{"environmentId":"%s","serverVersion":"0.4.0"}\n200' "$2" >"$MOCK/$1"
}

test_client_probe() {
  fixture public env1
  local out rc=0
  out=$(T3CTL_CONFIG="$T/missing" "$T3CTL" connect probe "$T3_CONNECT_URL" 2>&1) || rc=$?
  assert_eq "$rc" 0
  assert_contains "$out" "reachable from this device"
  printf '<html>OK</html>\n200' >"$MOCK/public"
  rc=0
  out=$("$T3CTL" connect probe "$T3_CONNECT_URL" 2>&1) || rc=$?
  assert_eq "$rc" 1
  assert_contains "$out" "Invalid T3 environment descriptor"
}

test_host_status_checks_routing_even_when_service_is_healthy() {
  runtime_report() { return 0; }
  user_bus_present() { return 0; }
  run_agent_systemctl() { return 0; }
  fixture local env1
  fixture public env1
  local out rc=0
  out=$(cmd_service_status 2>&1) || rc=$?
  assert_eq "$rc" 0
  assert_contains "$out" "public endpoint reaches this host"
  fixture public env2
  out=$(cmd_service_status 2>&1) || rc=$?
  assert_eq "$rc" 3
  assert_contains "$out" "different environment"
  printf 'Cloudflare Error\n530' >"$MOCK/public"
  rc=0
  out=$(cmd_service_status 2>&1) || rc=$?
  assert_eq "$rc" 3
  assert_contains "$out" "HTTP 530"
  unset -f runtime_report user_bus_present run_agent_systemctl
}

test_restart_waits_for_public_reachability() {
  user_bus_present() { return 0; }
  service_is_active() { return 0; }
  run_agent_systemctl() {
    [[ $* == 'show -p ControlGroup --value t3code.service' ]] || return 1
    printf '/user.slice/t3code.service\n'
  }
  run_as_agent() {
    cat >/dev/null
    printf '%s\n' "$*" >"$MOCK/restart"
    [[ ! -e $MOCK/recover ]] || fixture public env1
  }
  fixture local env1
  fixture public env2
  rm -f "$MOCK/restart"
  local out rc=0
  out=$(connect_restart 2>&1) || rc=$?
  assert_eq "$rc" 1
  assert_contains "$out" "different environment"
  assert_missing "$MOCK/restart"

  printf 'Cloudflare Error\n530' >"$MOCK/public"
  rm -f "$MOCK/recover"
  rc=0
  out=$(connect_restart 2>&1) || rc=$?
  assert_eq "$rc" 1
  assert_contains "$out" "public reachability did not verify"
  assert_eq "$(cat "$MOCK/restart")" "python3 - /user.slice/t3code.service 0"
  touch "$MOCK/recover"
  rc=0
  out=$(connect_restart 2>&1) || rc=$?
  assert_eq "$rc" 0
  assert_contains "$out" "tunnel replaced and public endpoint reaches this host"
}

run_tests
finish
