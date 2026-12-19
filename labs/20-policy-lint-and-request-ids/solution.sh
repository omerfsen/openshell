#!/usr/bin/env bash
# Lab 20 solution: replays the lab against your gateway.
source "$(dirname "$0")/../../scripts/autoplay.sh"
L=labs/20-policy-lint-and-request-ids

say "Lab 20 — Lint policies and trace requests"
run_quiet 'openshell sandbox delete trace'
say "Lint a policy offline, before any gateway sees it"
run "openshell policy lint $L/policy.yaml"
run "openshell policy lint $L/broken-policy.yaml"

say "Create a sandbox with the valid policy; lint what the gateway stored"
run "openshell sandbox create --name trace --from openshell-training/tools:0.1.12 --policy $L/policy.yaml --no-auto-providers --detach | tail -1"
run "openshell policy get trace --base --output json | jq '.policy' > /tmp/trace-policy.json && openshell policy lint /tmp/trace-policy.json"

say "Every inspected response carries a request ID"
run "openshell sandbox exec -n trace --no-login-shell -- curl -s -D - -o /dev/null https://postman-echo.com/get | grep -iE '^(HTTP|x-openshell)'"
run "openshell sandbox exec -n trace --no-login-shell -- curl -s -D - -o /dev/null -X POST https://postman-echo.com/post | grep -iE '^(HTTP|x-openshell)'"
run "openshell sandbox exec -n trace --no-login-shell -- curl -s -D - -o /dev/null https://postman-echo.com/headers | grep -iE '^(HTTP|x-openshell)'"

say "Which policy decided each request?"
run "sleep 2; openshell logs trace --since 5m --source sandbox 2>/dev/null | grep -oE 'HTTP:[A-Z]+ .*engine:l7\]'"

say "Join one request ID to its full OCSF record"
run 'openshell settings set trace --key ocsf_json_enabled --value true; sleep 12'
run "RID=\$(openshell sandbox exec -n trace --no-login-shell -- curl -s -D - -o /dev/null -X POST https://postman-echo.com/post | tr -d '\\r' | awk -F': ' 'tolower(\$1)==\"x-openshell-request-id\" {print \$2}'); echo \"\$RID\" > /tmp/trace-rid; echo \"request ID: \$RID\""
run "sleep 2; SUP=\$(docker ps --format '{{.Names}}' | grep -- '--trace-.*-supervisor\$'); docker logs --since 2m \"\$SUP\" 2>&1 | grep ' OCSF-JSON ' | sed 's/.* OCSF-JSON //' | jq -c --arg rid \"\$(cat /tmp/trace-rid)\" 'select(.metadata.correlation_uid == \$rid) | {class_name, action, rule: .firewall_rule, matched: .unmapped.matched_policies, request_id: .metadata.correlation_uid}'"

say "Change the policy: the generation in firewall_rule.version moves on"
run "openshell policy update trace --rule-name echo_api --binary /usr/bin/curl --add-allow 'postman-echo.com:443:POST:/post' --wait | tail -1"
run "RID=\$(openshell sandbox exec -n trace --no-login-shell -- curl -s -D - -o /dev/null -X POST https://postman-echo.com/post | tr -d '\\r' | awk -F': ' 'tolower(\$1)==\"x-openshell-request-id\" {print \$2}'); echo \"\$RID\" > /tmp/trace-rid; echo \"request ID: \$RID\""
run "sleep 2; SUP=\$(docker ps --format '{{.Names}}' | grep -- '--trace-.*-supervisor\$'); docker logs --since 2m \"\$SUP\" 2>&1 | grep ' OCSF-JSON ' | sed 's/.* OCSF-JSON //' | jq -c --arg rid \"\$(cat /tmp/trace-rid)\" 'select(.metadata.correlation_uid == \$rid) | {class_name, action, rule: .firewall_rule, matched: .unmapped.matched_policies}'"
run "SUP=\$(docker ps --format '{{.Names}}' | grep -- '--trace-.*-supervisor\$'); docker logs --since 5m \"\$SUP\" 2>&1 | grep ' OCSF-JSON ' | sed 's/.* OCSF-JSON //' | jq -c 'select(.unmapped.active_generation != null) | {message, active_generation: .unmapped.active_generation}' | tail -2"

say "Clean up"
run 'openshell sandbox delete trace; rm -f /tmp/trace-policy.json /tmp/trace-rid'
