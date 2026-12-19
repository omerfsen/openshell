#!/usr/bin/env bash
# Lab 22 solution: replays the lab against your gateway.
source "$(dirname "$0")/../../scripts/autoplay.sh"
L=labs/22-persistent-workspaces

say "Lab 22 — Persistent workspaces and in-place image updates"
run_quiet 'openshell sandbox delete keep'
say "Two versions of the same agent image"
run "docker build -q --build-arg AGENT_VERSION=v1 -t openshell-training/lab22-agent:v1 $L && docker build -q --build-arg AGENT_VERSION=v2 -t openshell-training/lab22-agent:v2 $L"

say "Turn on persistent workspaces and sandbox updates with a drop-in"
run "grep -v '^#' $L/gateway-updates.toml"
run "mkdir -p ~/.config/openshell/gateway.d && cp $L/gateway-updates.toml ~/.config/openshell/gateway.d/70-updates.toml && openshell-gateway config preflight"
run 'systemctl --user restart openshell-gateway; for i in $(seq 30); do openshell status 2>/dev/null | grep -q Connected && break; sleep 1; done; openshell status | grep Status'

say "A sandbox on v1, with some work in /sandbox"
run 'openshell sandbox create --name keep --from openshell-training/lab22-agent:v1 --no-auto-providers --detach | tail -1'
run "openshell sandbox exec -n keep --no-login-shell -- sh -c 'cat /usr/share/lab22/VERSION; echo \"notes from v1\" > /sandbox/notes.txt; pwd; ls /sandbox'"
run "docker volume ls --format '{{.Name}}' | grep openshell-workspace"
run "openshell sandbox get keep | grep -E '^  (Id|Phase):'"

say "The SDK venv from Lab 15"
run 'python3 -m venv /tmp/lab22-venv && /tmp/lab22-venv/bin/pip install -q --disable-pip-version-check openshell==0.1.12'
say "An update needs a stopped sandbox"
run "/tmp/lab22-venv/bin/python $L/update_image.py keep openshell-training/lab22-agent:v2"
run 'openshell sandbox stop keep; for i in $(seq 40); do openshell sandbox get keep | grep -q "Phase: Stopped" && break; sleep 1; done'
run "/tmp/lab22-venv/bin/python $L/update_image.py keep openshell-training/lab22-agent:v2"
run 'openshell sandbox start keep; for i in $(seq 60); do openshell sandbox get keep | grep -q "Phase: Ready" && break; sleep 1; done'

say "Same sandbox ID, new image, same /sandbox"
run "openshell sandbox get keep | grep -E '^  (Id|Phase):'"
run "openshell sandbox exec -n keep --no-login-shell -- sh -c 'cat /usr/share/lab22/VERSION; cat /sandbox/notes.txt'"

say "Clean up: deleting the sandbox removes its workspace volume"
run 'openshell sandbox delete keep'
run "sleep 2; docker volume ls --quiet --filter name=openshell-workspace | wc -l"
run 'rm ~/.config/openshell/gateway.d/70-updates.toml && systemctl --user restart openshell-gateway'
run 'for i in $(seq 30); do openshell status 2>/dev/null | grep -q Connected && break; sleep 1; done; openshell status | grep Status'
run 'docker image rm openshell-training/lab22-agent:v1 openshell-training/lab22-agent:v2 >/dev/null; rm -rf /tmp/lab22-venv'
