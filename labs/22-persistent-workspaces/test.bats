#!/usr/bin/env bats
# Lab 22: persistent Docker workspaces and an in-place image update.
# These checks install the lab's drop-in and restart the gateway, then put
# back whatever was there before.

load ../../tests/helpers

NAME=lab22-keep
DROPIN_DIR="$HOME/.config/openshell/gateway.d"
DROPIN="$DROPIN_DIR/70-updates.toml"
V1=openshell-training/lab22-agent:v1
V2=openshell-training/lab22-agent:v2

setup_file() {
  ensure_tools_image
  docker build -q --build-arg "BASE=$TOOLS_IMAGE" --build-arg AGENT_VERSION=v1 -t "$V1" "$BATS_TEST_DIRNAME" >/dev/null
  docker build -q --build-arg "BASE=$TOOLS_IMAGE" --build-arg AGENT_VERSION=v2 -t "$V2" "$BATS_TEST_DIRNAME" >/dev/null
  export VENV="${LAB22_VENV:-$BATS_FILE_TMPDIR/lab22-venv}"
  if [[ ! -x "$VENV/bin/python" ]]; then
    python3 -m venv "$VENV"
    "$VENV/bin/pip" install -q "openshell==${TRAINING_VERSION}"
  fi
  mkdir -p "$DROPIN_DIR"
  if [[ -f "$DROPIN" ]]; then
    cp "$DROPIN" "$BATS_FILE_TMPDIR/70-updates.toml.before"
  fi
  cp "$BATS_TEST_DIRNAME/gateway-updates.toml" "$DROPIN"
  restart_gateway
  delete_sandbox "$NAME"
  openshell sandbox create --name "$NAME" --from "$V1" --no-auto-providers --detach >/dev/null
  sx "$NAME" sh -c 'echo "notes from v1" > /sandbox/notes.txt'
  openshell sandbox get "$NAME" | awk '/^  Id:/ { print $2 }' >"$BATS_FILE_TMPDIR/id-before"
  [ -s "$BATS_FILE_TMPDIR/id-before" ]
}

teardown_file() {
  delete_sandbox "$NAME"
  if [[ -f "$BATS_FILE_TMPDIR/70-updates.toml.before" ]]; then
    cp "$BATS_FILE_TMPDIR/70-updates.toml.before" "$DROPIN"
  else
    rm -f "$DROPIN"
  fi
  restart_gateway
  docker image rm "$V1" "$V2" >/dev/null 2>&1 || true
}

phase_is() {
  openshell sandbox get "$NAME" 2>/dev/null | grep -q "Phase: $1"
}

update_image() {
  "$VENV/bin/python" "$BATS_TEST_DIRNAME/update_image.py" "$NAME" "$1"
}

workspace_volume() {
  local id
  id="$(docker ps -a --format '{{.Names}}' | grep -- "--${NAME}-" | grep -v supervisor | head -1)"
  docker inspect "$id" --format '{{range .Mounts}}{{if eq .Destination "/sandbox"}}{{.Type}} {{.Name}}{{end}}{{end}}'
}

@test "the drop-in passes preflight" {
  run openshell-gateway config preflight --path "$BATS_TEST_DIRNAME/gateway-updates.toml"
  [ "$status" -eq 0 ]
}

@test "/sandbox is a named Docker volume" {
  run workspace_volume
  [[ "$output" == "volume openshell-workspace-"* ]]
}

@test "the sandbox starts on v1" {
  run sx "$NAME" cat /usr/share/lab22/VERSION
  [ "$output" = "v1" ]
}

@test "an image update is refused while the sandbox runs" {
  run update_image "$V2"
  [ "$status" -ne 0 ]
  [[ "$output" == *"refused: FAILED_PRECONDITION"* ]]
}

@test "a stopped sandbox takes the new image" {
  openshell sandbox stop "$NAME" >/dev/null
  EVENTUALLY_TRIES=40 EVENTUALLY_DELAY=1 eventually phase_is Stopped
  run update_image "$V2"
  [ "$status" -eq 0 ]
  [[ "$output" == *"image=$V2"* ]]
  openshell sandbox start "$NAME" >/dev/null
  EVENTUALLY_TRIES=60 EVENTUALLY_DELAY=1 eventually phase_is Ready
}

@test "after the update it runs v2" {
  run sx "$NAME" cat /usr/share/lab22/VERSION
  [ "$output" = "v2" ]
}

@test "the sandbox ID did not change" {
  [ -s "$BATS_FILE_TMPDIR/id-before" ]
  run openshell sandbox get "$NAME"
  [[ "$output" == *"Id: $(cat "$BATS_FILE_TMPDIR/id-before")"* ]]
}

@test "the workspace survived the update" {
  run sx "$NAME" cat /sandbox/notes.txt
  [ "$output" = "notes from v1" ]
}
