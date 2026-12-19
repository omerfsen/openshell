# Lab 19 (bonus) — New in 0.1.5 and 0.1.6: gateway auth, sandbox flags, push config

**Goal:** try the 0.1.5 and 0.1.6 features you can run on one machine: the gateway's
authentication rule and audit events, two new `sandbox create` flags, suspend, and push-based
config delivery.
**Time:** ~20 minutes. **Prerequisite:** the course (at least Labs 01–07).

The course started on 0.1.4, and this lab first covered the upgrade to 0.1.6. The course now
targets 0.1.12, so these features are already on your machine. Labs 20–22 cover what came
after.

## What changed in 0.1.5 and 0.1.6

[v0.1.5](https://github.com/ai-openshell/openshell/releases/tag/v0.1.5) (2026-10-20) and
[v0.1.6](https://github.com/ai-openshell/openshell/releases/tag/v0.1.6) (2026-10-27). The
ones this lab covers:

| Release | Change | Section |
|---|---|---|
| 0.1.6 | Gateways refuse to start with no authentication configured | 1 |
| 0.1.5, 0.1.6 | Gateway audit events for rejected and accepted credentials | 2 |
| 0.1.5 | `sandbox create --env-from` and `--annotation` | 3 |
| 0.1.5 | Reserved `internal.openshell.ai/` annotation prefix | 3 |
| 0.1.6 | `sandbox suspend` / `sandbox resume` (driver permitting) | 4 |
| 0.1.5 | Push-based config delivery: policy changes in about a second | 5 |

Others you should know about but cannot try on one Docker host: OCSF files renamed from
`openshell-ocsf.*.log` to `*.jsonl` (update your log collector patterns), OCSF events over
OTLP, MicroVM bind mounts, a shared supervisor on Kubernetes (experimental), and new Helm
values.

## 1. The gateway must authenticate someone

Since 0.1.6, a gateway refuses to start unless OIDC, mTLS, or gateway JWTs are configured. The
local Debian/Ubuntu gateway uses mTLS, so it starts, and its log says so:

```shell
openshell status | grep -E 'Status|Authentication|Version'
journalctl --user -u openshell-gateway -b | grep -o 'mTLS user authentication enabled' | tail -1
```

```text
  Status: Connected
  Authentication: Authenticated (mTLS transport)
  Version: 0.1.12
mTLS user authentication enabled
```

A gateway you configured yourself with no auth at all will not start. For trusted local
development only, `allow_unauthenticated_users = true` under `[openshell.gateway.auth]` brings
back the old behavior, and since 0.1.8 `config preflight` warns when it is set.

## 2. The gateway audits who it lets in

The gateway writes OCSF Authentication events. Send it a request with no client certificate
and no token. curl speaks enough gRPC for this:

```shell
curl -sk --http2 -i -X POST -H 'content-type: application/grpc' -H 'te: trailers' \
  --data-binary @/dev/null https://127.0.0.1:17670/openshell.v1.OpenShell/ListSandboxes |
  grep -iE 'grpc-(status|message)'
```

```text
grpc-status: 16
grpc-message: missing%20authorization%20header
```

HTTP 200 is normal for gRPC. The real answer is the `grpc-status` trailer: 16 is
`UNAUTHENTICATED`. The gateway log has the audit line:

```shell
journalctl --user -u openshell-gateway --since -2min | grep 'AUTH:LOGON'
```

```text
OCSF AUTH:LOGON [LOW] DENIED unknown from 127.0.0.1:51836 [op:/openshell.v1.OpenShell/ListSandboxes reason:missing_credential]
OCSF AUTH:LOGON [INFO] ALLOWED user:openshell-client from 127.0.0.1:52832 [protocol:mtls op:/openshell.v1.OpenShell/GetGatewayInfo]
```

You also see `ALLOWED` lines: the first time the gateway accepts a credential (your CLI's
client certificate, a sandbox's JWT), it records one logon. Repeated requests with the same
credential log nothing, so supervisor polling does not flood the log. The events never
contain the credential itself. In a SIEM, select rejected requests with `status_id: 2`.
Lab 21 shows the other half of the gateway's audit trail: a record of every change.

## 3. Two `sandbox create` flags

**`--env-from KEY[=ENVVAR]`** sets a sandbox environment variable from the CLI's own
environment, so the value never appears on the command line, in shell history, or in `ps`:

```shell
export LAB19_TOKEN=demo-value-19
openshell sandbox create --name lab19-new --from openshell-training/tools:0.1.12 \
  --no-auto-providers --detach \
  --env-from LAB19_TOKEN --env-from API_TOKEN=LAB19_TOKEN \
  --annotation team=platform --annotation 'note=has spaces / and ='
openshell sandbox exec -n lab19-new --no-login-shell -- \
  sh -c 'echo "LAB19_TOKEN=$LAB19_TOKEN API_TOKEN=$API_TOKEN"'
# LAB19_TOKEN=demo-value-19 API_TOKEN=demo-value-19
```

`API_TOKEN=LAB19_TOKEN` renames on the way in. An unset source variable is refused before
anything is created:

```text
$ openshell sandbox create ... --env-from NOPE_NOT_SET
Error:   × --env-from source environment variable 'NOPE_NOT_SET' is not set or is not valid Unicode
```

The CLI notices the name and warns you:

```text
⚠ LAB19_TOKEN looks like a credential passed as a plain environment variable.
  The agent inside the sandbox can read this value directly.
  To hide it from the agent, use a provider instead of --env.
```

That warning is right: this is still a plain environment variable, and the agent can read
it. For a real secret, a provider (Lab 08) is better, because the agent only ever sees a
placeholder.

**`--annotation KEY=VALUE`** attaches non-secret metadata. Values may contain `/`, spaces and
`=`:

```shell
openshell sandbox get lab19-new | sed -n '/Annotations/,/Conditions/p' | grep -v internal.openshell
```

```text
  Annotations:
    note: has spaces / and =
    team: platform
```

The `internal.openshell.ai/` keys you filtered out belong to OpenShell itself (auth epoch,
token ID, runtime generation). You cannot set them:

```text
$ openshell sandbox create ... --annotation internal.openshell.ai/x=1
Error:   × code: 'Client specified an invalid argument', message: "annotations key
  │ 'internal.openshell.ai/x' uses the reserved 'internal.openshell.ai/' prefix"
```

## 4. Suspend and resume

`openshell sandbox suspend` keeps the sandbox's memory state and frees its CPU; `sandbox
resume` continues it. It needs a compute driver that supports it, and Docker does not:

```shell
openshell sandbox suspend lab19-new
```

```text
Error:   × code: 'The system is not in a state required for the operation's
  │ execution', message: "compute driver does not support sandbox suspend"
```

That is the documented behavior: drivers without support return an error, and the sandbox
keeps running. Use `sandbox stop` / `start` (Lab 02) on Docker.

## 5. Policy changes in about a second

By default, supervisors **poll** the gateway for policy and settings about every 10 seconds.
That is why Lab 07's `--wait` takes so long. 0.1.5 added **push** delivery over the existing
supervisor session. Polling is still the default, so measure it first:

```shell
openshell sandbox create --name lab19-cfg --from openshell-training/tools:0.1.12 \
  --policy labs/07-policy-lifecycle/policy.yaml --no-auto-providers --detach
time openshell policy update lab19-cfg --rule-name r1 --binary /usr/bin/curl \
  --add-endpoint example1.com:443 --wait
```

Expect anything up to about 10 seconds, depending on where the change lands in the poll
cycle. Now switch the gateway to push with a **drop-in config**. Since 0.1.12 the gateway
merges every `*.toml` file in `~/.config/openshell/gateway.d/` over its base config, in name
order, so you add one setting without touching anything else (Lab 21 goes deeper).
[`gateway-push.toml`](gateway-push.toml) holds just that setting:

```shell
cat labs/19-whats-new-0.1.6/gateway-push.toml
openshell-gateway config preflight --path labs/19-whats-new-0.1.6/gateway-push.toml && echo valid
mkdir -p ~/.config/openshell/gateway.d
cp labs/19-whats-new-0.1.6/gateway-push.toml ~/.config/openshell/gateway.d/50-push.toml
openshell-gateway config preflight      # config: merged .../gateway.d/50-push.toml
systemctl --user restart openshell-gateway
openshell sandbox list                  # wait for lab19-cfg to be Ready again
time openshell policy update lab19-cfg --rule-name r2 --binary /usr/bin/curl \
  --add-endpoint example2.com:443 --wait
```

On the test machine, every push run took **1.0 s**, against up to 10 s with polling. The
supervisor's session line in the gateway log changes from `config_push=false` to
`config_push=true`. Supervisors that cannot take pushed config keep polling, so mixing
versions is safe.

## 6. Clean up

```shell
openshell sandbox delete lab19-new lab19-cfg
rm ~/.config/openshell/gateway.d/50-push.toml && systemctl --user restart openshell-gateway
```

## Watch the solution

Every step of this lab, typed and run against a real gateway:

```shell
make replay LAB=19          # scriptreplay (util-linux, preinstalled)
make replay-cast LAB=19     # asciinema
labs/19-whats-new-0.1.6/solution.sh   # replay it live against your own gateway (PAUSE=0 for full speed)
```

## Check your work

```shell
bats labs/19-whats-new-0.1.6/test.bats
```

**Next:** [Lab 20 — Lint policies and trace requests](../20-policy-lint-and-request-ids/README.md)
