#!/usr/bin/env bash
# Lab 21 solution: replays the lab against your gateway.
source "$(dirname "$0")/../../scripts/autoplay.sh"
L=labs/21-gateway-audit-trail

say "Lab 21 — The gateway's audit trail"
run_quiet 'openshell sandbox delete audit'
say "Every change you make is already recorded, as shorthand in the gateway log"
run "journalctl --user -u openshell-gateway --since -30min | grep -oE 'OCSF API:[A-Z]+ .*' | tail -4"

say "Turn on more detail with a gateway.d drop-in"
run "cat $L/gateway-audit.toml | grep -v '^#'"
run "mkdir -p ~/.config/openshell/gateway.d && sed \"s#@HOME@#\$HOME#\" $L/gateway-audit.toml > ~/.config/openshell/gateway.d/60-audit.toml"
run 'openshell-gateway config preflight'
run 'systemctl --user restart openshell-gateway; for i in $(seq 30); do openshell status 2>/dev/null | grep -q Connected && break; sleep 1; done; openshell status | grep Status'

say "Make some changes"
run 'openshell sandbox create --name audit --from openshell-training/tools:0.1.12 --no-auto-providers --detach | tail -1'
run "openshell sandbox exec -n audit --no-login-shell -- sh -c 'echo hello from audit; exit 3'"
run 'openshell settings set audit --key ocsf_json_enabled --value true'
run 'openshell sandbox delete no-such-sandbox'

say "The shorthand: who, from where, which operation, on what"
run "sleep 1; journalctl --user -u openshell-gateway --since -2min | grep -oE 'OCSF API:[A-Z]+ .*' | tail -5"

say "The JSON file has the details: the exec command and the setting value"
run 'ls -l ~/.local/state/openshell/gateway-ocsf.jsonl'
run "jq -c 'select(.class_uid == 6003) | {activity: .activity_name, op: .api.operation, resources: [.resources[] | {type, name, data}], status_detail}' ~/.local/state/openshell/gateway-ocsf.jsonl | tail -4"

say "The supervisor recorded the process itself, with its exit code"
run "openshell logs audit --since 5m --source sandbox 2>/dev/null | grep -oE 'PROC:[A-Z]+ .*' | tail -3"

say "Clean up"
run 'openshell sandbox delete audit'
run 'rm ~/.config/openshell/gateway.d/60-audit.toml ~/.local/state/openshell/gateway-ocsf.jsonl && systemctl --user restart openshell-gateway'
run 'for i in $(seq 30); do openshell status 2>/dev/null | grep -q Connected && break; sleep 1; done; openshell status | grep Status'
