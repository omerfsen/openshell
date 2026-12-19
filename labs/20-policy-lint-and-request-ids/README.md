# Lab 20 (bonus) — Lint policies and trace requests

**Goal:** catch policy mistakes before a gateway sees them, follow one request from the
response your agent got to the full audit record, and read which policy decided it.
**Time:** ~20 minutes. **Prerequisite:** Labs 05, 07, and 14.

## What changed in 0.1.9 to 0.1.12

| Release | Change | Section |
|---|---|---|
| 0.1.10 | `openshell policy lint`: validate a policy file offline, all errors at once | 1 |
| 0.1.9 | Every inspected HTTP response carries an `X-OpenShell-Request-ID` | 2 |
| 0.1.9 | The same ID is `metadata.correlation_uid` in the OCSF record | 4 |
| 0.1.12 | A request decision names the policy that decided it (`policy:<name>` or `policy:-`) | 3 |
| 0.1.12 | `firewall_rule.version` is the policy generation; `unmapped.matched_policies` lists the deciding policies | 4, 5 |

## 1. Lint a policy offline

Until 0.1.10 you found a policy mistake when `sandbox create` or `policy set` refused it, one
error at a time. `policy lint` runs the same checks on a file, with no gateway, and reports
every problem it finds:

```shell
openshell policy lint labs/20-policy-lint-and-request-ids/policy.yaml
```

```text
Policy is valid (offline): labs/20-policy-lint-and-request-ids/policy.yaml
Gateway checks for providers, external middleware, images and drivers are not run.
```

[`broken-policy.yaml`](broken-policy.yaml) has three mistakes, each commented in the file:

```shell
openshell policy lint labs/20-policy-lint-and-request-ids/broken-policy.yaml; echo "exit $?"
```

```text
Error:   × policy is invalid:
  │ - network policies 'echo_again' endpoint[0] (postman-echo.com:443) and 'echo_api' endpoint[0] (postman-
  │ echo.com:443) overlap on port(s) 443 with conflicting metadata: enforcement=2 vs 1
  │ - network policy 'anywhere': invalid host wildcard '*'; middle DNS label wildcards must be the entire
  │ label '*' and recursive '**' is only allowed as the entire first label
  │ - network policy 'echo_api': endpoint 0 has invalid L7 configuration: rules and access are mutually
  │ exclusive

exit 1
```

A nonzero exit code makes it a CI gate next to the prover's (Lab 11): lint says the policy is
well formed, the prover says what it allows.

Lint needs no gateway. Point the CLI at a port where nothing listens and it still works:

```shell
OPENSHELL_GATEWAY_ENDPOINT=https://127.0.0.1:1 openshell policy lint labs/20-policy-lint-and-request-ids/policy.yaml
```

What lint cannot check is what only the gateway knows: whether a provider exists, whether
an image can be pulled. To lint the policy a running sandbox actually uses, export it as JSON
(lint reads JSON too): the default `policy get` output has a status header above the policy.

## 2. Every response carries a request ID

[`policy.yaml`](policy.yaml) gives curl read-only access to `postman-echo.com`, with one
explicit `deny_rules` entry for `GET /headers`:

```shell
openshell sandbox create --name trace --from openshell-training/tools:0.1.12 \
  --policy labs/20-policy-lint-and-request-ids/policy.yaml --no-auto-providers --detach
openshell policy get trace --base --output json | jq '.policy' > /tmp/trace-policy.json
openshell policy lint /tmp/trace-policy.json
```

Make three requests: one allowed, one that no rule allows, and one a deny rule catches.
Show only the status line and the OpenShell headers:

```shell
for args in 'https://postman-echo.com/get' '-X POST https://postman-echo.com/post' \
            'https://postman-echo.com/headers'; do
  openshell sandbox exec -n trace --no-login-shell -- \
    curl -s -D - -o /dev/null $args | grep -iE '^(HTTP|x-openshell)'
done
```

```text
HTTP/1.1 200 OK
x-openshell-request-id: 2c3222ff-1736-4164-bc52-568b7a062510
HTTP/1.1 403 Forbidden
X-OpenShell-Policy: echo_api
x-openshell-request-id: b6027388-9a71-4f0e-aeec-e7215cc141b2
HTTP/1.1 403 Forbidden
X-OpenShell-Policy: echo_api
x-openshell-request-id: 685cac55-b062-4c29-b8a3-ab1c3a0abb4c
```

Every response the proxy inspected has an `x-openshell-request-id`, allowed or denied.
Denied ones also say which policy covers the connection (`x-openshell-policy`). Log the ID
with your agent's own logs, and you can find the exact policy decision later.

## 3. Which policy decided the request?

```shell
openshell logs trace --since 5m --source sandbox | grep -oE 'HTTP:[A-Z]+ .*engine:l7\]'
```

```text
HTTP:GET [INFO] ALLOWED GET https://postman-echo.com/get [policy:echo_api engine:l7]
HTTP:POST [MED] DENIED POST https://postman-echo.com/post [policy:- engine:l7]
HTTP:GET [MED] DENIED GET https://postman-echo.com/headers [policy:echo_api engine:l7]
```

Since 0.1.12 each request decision names the policy whose rule decided it:

- `policy:echo_api` on the allowed `GET /get`: the `read-only` preset of `echo_api` allowed it.
- `policy:-` on the `POST`: no rule in any policy matched, so the default deny decided.
  (`-` also appears when several policies decided together.)
- `policy:echo_api` on `GET /headers`: its deny rule decided, even though `read-only` would
  have allowed a GET.

The `x-openshell-policy` header in section 2 is different: it names the policy that owns the
**connection** (host and port), so a request no rule decided still shows `echo_api` there.
When you debug a denial, `policy:-` in the log means "add a rule", and a policy name means
"a rule you wrote denied this".

## 4. Join the request ID to its full OCSF record

Turn on the full OCSF JSON (Lab 14), make one denied request, and keep its ID:

```shell
openshell settings set trace --key ocsf_json_enabled --value true
sleep 12   # the supervisor picks the setting up on its next poll
RID=$(openshell sandbox exec -n trace --no-login-shell -- curl -s -D - -o /dev/null \
  -X POST https://postman-echo.com/post | tr -d '\r' |
  awk -F': ' 'tolower($1)=="x-openshell-request-id" {print $2}')
echo "$RID"
```

The supervisor writes the JSON records to its container log. Select the one whose
`metadata.correlation_uid` is that ID:

```shell
SUP=$(docker ps --format '{{.Names}}' | grep -- '--trace-.*-supervisor$')
docker logs --since 2m "$SUP" 2>&1 | grep ' OCSF-JSON ' | sed 's/.* OCSF-JSON //' |
  jq -c --arg rid "$RID" 'select(.metadata.correlation_uid == $rid) |
    {class_name, action, rule: .firewall_rule, matched: .unmapped.matched_policies}'
```

```text
f00ab579-e8ff-4ce3-836c-c9f7f49b6767
{"class_name":"HTTP Activity","action":"Denied","rule":{"name":"-","type":"l7","version":"1"},"matched":[]}
```

`firewall_rule.name` is the deciding policy (`-` here), and `firewall_rule.version` is the
**policy generation** that made the decision. `unmapped.matched_policies` lists the policies
that decided it: none here.

## 5. A policy change moves the generation on

Allow the POST. `--add-allow` cannot add a rule next to an `access` preset, so the CLI first
expands `read-only` into the explicit rules it stands for, and says so:

```shell
openshell policy update trace --rule-name echo_api --binary /usr/bin/curl \
  --add-allow 'postman-echo.com:443:POST:/post' --wait
```

```text
! expanded access preset 'read-only' to explicit rules for endpoint postman-echo.com:443
✓ Policy version 2 submitted (hash: 00110741cb5e)
✓ Policy version 2 loaded (active version: 2)
```

Make the same POST again and select its record, as in section 4:

```text
{"class_name":"HTTP Activity","action":"Allowed","rule":{"name":"echo_api","type":"l7","version":"2"},"matched":["echo_api"]}
```

Now the request is `Allowed`, `echo_api` decided it, and the generation is higher. With the
generation in every record you can tell which policy version allowed or denied something,
even after it changed. The supervisor also logs when a new generation becomes active:

```shell
docker logs --since 5m "$SUP" 2>&1 | grep ' OCSF-JSON ' | sed 's/.* OCSF-JSON //' |
  jq -c 'select(.unmapped.active_generation != null) | {message, active_generation: .unmapped.active_generation}' | tail -2
```

```text
{"message":"Policy reloaded successfully [policy_hash:00110741cb5ed4c2c06bba0a3862f70b9e7d545fa519964fe0ccadce8fd503ac]","active_generation":2}
```

## 6. Clean up

```shell
openshell sandbox delete trace
rm -f /tmp/trace-policy.json
```

## Watch the solution

Every step of this lab, typed and run against a real gateway:

```shell
make replay LAB=20          # scriptreplay (util-linux, preinstalled)
make replay-cast LAB=20     # asciinema
labs/20-policy-lint-and-request-ids/solution.sh   # replay it live against your own gateway (PAUSE=0 for full speed)
```

## Check your work

```shell
bats labs/20-policy-lint-and-request-ids/test.bats
```

**Next:** [Lab 21 — The gateway's audit trail](../21-gateway-audit-trail/README.md)
