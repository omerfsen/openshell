#!/usr/bin/env bats
# Lab 20: offline policy lint, request IDs, and the policy behind each decision.

load ../../tests/helpers

NAME=lab20-trace

setup_file() {
  ensure_tools_image
  create_sandbox "$NAME" --policy "$BATS_TEST_DIRNAME/policy.yaml"
}

teardown_file() {
  delete_sandbox "$NAME"
}

# Response headers of a request made with curl inside the sandbox, CRs removed.
headers() {
  sx "$NAME" curl -s -D - -o /dev/null --max-time 10 "$@" | tr -d '\r'
}

request_id() {
  headers "$@" | awk -F': ' 'tolower($1) == "x-openshell-request-id" { print $2 }'
}

supervisor_container() {
  docker ps --format '{{.Names}}' | grep -- "--${NAME}-.*-supervisor$" | head -1
}

# The supervisor's OCSF JSON record for one request ID, as compact JSON.
ocsf_record() {
  docker logs --since 5m "$(supervisor_container)" 2>&1 | grep ' OCSF-JSON ' |
    sed 's/.* OCSF-JSON //' |
    jq -c --arg rid "$1" 'select(.metadata.correlation_uid == $rid and .class_uid == 4002)'
}

@test "lint accepts the lab policy" {
  run openshell policy lint "$BATS_TEST_DIRNAME/policy.yaml"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Policy is valid (offline)"* ]]
}

@test "lint reports all three mistakes in the broken policy at once" {
  run openshell policy lint "$BATS_TEST_DIRNAME/broken-policy.yaml"
  [ "$status" -ne 0 ]
  [[ "$output" == *"invalid host wildcard '*'"* ]]
  [[ "$output" == *"rules and access are mutually exclusive"* ]]
  [[ "$output" == *"overlap on port(s) 443"* ]]
}

@test "lint needs no gateway" {
  OPENSHELL_GATEWAY_ENDPOINT=https://127.0.0.1:1 run openshell policy lint "$BATS_TEST_DIRNAME/policy.yaml"
  [ "$status" -eq 0 ]
}

@test "the policy exported from the gateway lints clean" {
  openshell policy get "$NAME" --base --output json | jq '.policy' >"$BATS_TEST_TMPDIR/exported.json"
  run openshell policy lint "$BATS_TEST_TMPDIR/exported.json"
  [ "$status" -eq 0 ]
}

@test "an allowed response carries an X-OpenShell-Request-ID" {
  run request_id https://postman-echo.com/get
  [[ "$output" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]
}

@test "a denied response carries the request ID and the connection's policy" {
  run headers -X POST https://postman-echo.com/post
  [[ "$output" == *"403"* ]]
  [[ "${output,,}" == *"x-openshell-request-id: "* ]]
  [[ "${output,,}" == *"x-openshell-policy: echo_api"* ]]
}

@test "a deny rule names its policy as the decider" {
  http_code "$NAME" https://postman-echo.com/headers >/dev/null
  log_has "$NAME" 'HTTP:GET .*DENIED .*/headers \[policy:echo_api engine:l7\]'
}

@test "a request no rule decides shows policy:-" {
  http_code "$NAME" -X POST https://postman-echo.com/post >/dev/null
  log_has "$NAME" 'HTTP:POST .*DENIED .*/post \[policy:- engine:l7\]'
}

@test "a request ID joins to its OCSF record, with the policy generation" {
  openshell settings set "$NAME" --key ocsf_json_enabled --value true >/dev/null
  json_on() {
    rid="$(request_id -X POST https://postman-echo.com/post)"
    sleep 1
    [ -n "$(ocsf_record "$rid")" ]
  }
  EVENTUALLY_TRIES=8 EVENTUALLY_DELAY=3 eventually json_on
  record="$(ocsf_record "$rid")"
  [ "$(jq -r '.action' <<<"$record" | head -1)" = "Denied" ]
  [ "$(jq -r '.firewall_rule.name' <<<"$record" | head -1)" = "-" ]
  [[ "$(jq -r '.firewall_rule.version' <<<"$record" | head -1)" =~ ^[0-9]+$ ]]
}

@test "a policy change advances the generation on later decisions" {
  version_recorded() {
    rid="$(request_id -X POST https://postman-echo.com/post)"
    sleep 1
    before="$(ocsf_record "$rid" | jq -r '.firewall_rule.version' | head -1)"
    [[ "$before" =~ ^[0-9]+$ ]]
  }
  EVENTUALLY_TRIES=8 EVENTUALLY_DELAY=2 eventually version_recorded
  openshell policy update "$NAME" --rule-name echo_api --binary /usr/bin/curl \
    --add-allow 'postman-echo.com:443:POST:/post' --wait >/dev/null
  allowed_recorded() {
    rid="$(request_id -X POST https://postman-echo.com/post)"
    sleep 1
    record="$(ocsf_record "$rid")"
    [ -n "$record" ]
  }
  EVENTUALLY_TRIES=8 EVENTUALLY_DELAY=2 eventually allowed_recorded
  [ "$(jq -r '.action' <<<"$record" | head -1)" = "Allowed" ]
  [ "$(jq -r '.firewall_rule.name' <<<"$record" | head -1)" = "echo_api" ]
  after="$(jq -r '.firewall_rule.version' <<<"$record" | head -1)"
  ((after > before))
}
