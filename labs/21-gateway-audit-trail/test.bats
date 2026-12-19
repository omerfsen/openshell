#!/usr/bin/env bats
# Lab 21: gateway drop-in configs and the gateway's audit trail.
# These checks install the lab's drop-in and restart the gateway, then put
# back whatever was there before.

load ../../tests/helpers

NAME=lab21-audit
DROPIN_DIR="$HOME/.config/openshell/gateway.d"
DROPIN="$DROPIN_DIR/60-audit.toml"
JSONL="$HOME/.local/state/openshell/gateway-ocsf.jsonl"

setup_file() {
  ensure_tools_image
  mkdir -p "$DROPIN_DIR"
  if [[ -f "$DROPIN" ]]; then
    cp "$DROPIN" "$BATS_FILE_TMPDIR/60-audit.toml.before"
  fi
  [[ -e "$JSONL" ]] && touch "$BATS_FILE_TMPDIR/jsonl-existed"
  sed "s#@HOME@#$HOME#" "$BATS_TEST_DIRNAME/gateway-audit.toml" >"$DROPIN"
  # Only records from this run count; an earlier run may have left some.
  export START_MS="$(($(date +%s) * 1000))"
  restart_gateway
  create_sandbox "$NAME"
  sx "$NAME" sh -c 'echo lab21; exit 3' || true
  openshell settings set "$NAME" --key ocsf_json_enabled --value true >/dev/null
  openshell sandbox delete lab21-no-such-sandbox >/dev/null 2>&1 || true
  sleep 2
}

teardown_file() {
  delete_sandbox "$NAME"
  if [[ -f "$BATS_FILE_TMPDIR/60-audit.toml.before" ]]; then
    cp "$BATS_FILE_TMPDIR/60-audit.toml.before" "$DROPIN"
  else
    rm -f "$DROPIN"
  fi
  restart_gateway
  [[ -e "$BATS_FILE_TMPDIR/jsonl-existed" ]] || rm -f "$JSONL"
}

# Gateway API Activity records (class 6003) from this run, compact.
api_records() {
  jq -c --argjson start "$START_MS" 'select(.class_uid == 6003 and .time >= $start)' "$JSONL"
}

@test "the drop-in passes preflight and is reported as merged" {
  run openshell-gateway config preflight
  [ "$status" -eq 0 ]
  [[ "$output" == *"merged"*"60-audit.toml"* ]]
}

@test "the gateway loaded the drop-in at startup" {
  run journalctl --user -u openshell-gateway --since -5min --no-pager
  [[ "$output" == *"drop-in configs"*"60-audit.toml"* ]]
}

@test "creating a sandbox is recorded as API:CREATE" {
  run journalctl --user -u openshell-gateway --since -5min --no-pager
  [[ "$output" == *"OCSF API:CREATE"*"CreateSandbox"* ]]
}

@test "a delete that found nothing is recorded as a no-op" {
  run journalctl --user -u openshell-gateway --since -5min --no-pager
  [[ "$output" == *"OCSF API:DELETE"*"sandbox:lab21-no-such-sandbox"*"no_op:already_absent"* ]]
}

@test "the gateway writes this run's OCSF events to the JSONL file" {
  [ -s "$JSONL" ]
  [ -n "$(api_records)" ]
}

@test "capture_exec_command records the exec arguments" {
  run api_records
  [[ "$output" == *'"command":["sh","-c","echo lab21; exit 3"]'* ]]
}

@test "capture_setting_values records the value that was set" {
  run api_records
  [[ "$output" == *'{"data":{"value":true},"name":"ocsf_json_enabled","type":"setting"}'* ]]
}

@test "the supervisor records the exec's exit code as PROC:TERMINATE" {
  log_has "$NAME" 'PROC:TERMINATE .*\[exit:3\]'
}
