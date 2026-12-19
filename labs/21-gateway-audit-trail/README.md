# Lab 21 (bonus) — The gateway's audit trail

**Goal:** see the record the gateway keeps of every change made through it, add the details
an auditor asks for with a drop-in config, and match it with the supervisor's record of what
ran inside the sandbox.
**Time:** ~20 minutes. **Prerequisite:** Labs 01 and 14.

## What changed in 0.1.9 to 0.1.12

| Release | Change | Section |
|---|---|---|
| 0.1.9 | The gateway writes an OCSF API Activity record for every change: who, from where, what | 1 |
| 0.1.9 | A delete that found nothing is marked (`no_op:already_absent`) | 4 |
| 0.1.10 | Opt-in capture of exec arguments and setting values | 2, 5 |
| 0.1.12 | `gateway.d/*.toml` drop-in configs, merged over `gateway.toml` in name order | 2 |
| 0.1.12 | The supervisor logs `PROC:LAUNCH` and `PROC:TERMINATE` with the exit code | 6 |

Lab 14 covered the **supervisor's** log: what the agent tried. This lab is the **gateway's**
log: what people and programs asked the gateway to do.

## 1. Every change is already recorded

You have been making changes all course long. The gateway wrote one record for each, as a
shorthand line in its journal:

```shell
journalctl --user -u openshell-gateway --since -30min | grep -oE 'OCSF API:[A-Z]+ .*' | tail -4
```

```text
OCSF API:UPDATE [INFO] user:openshell-client from 127.0.0.1:53678 [op:/openshell.v1.OpenShell/UpdateConfig workspace:default sandbox:trace policy:00110741cb5ed4c2c06bba0a3862f70b9e7d545fa519964fe0ccadce8fd503ac]
OCSF API:OTHER [INFO] user:openshell-client from 127.0.0.1:39386 [op:/openshell.v1.OpenShell/ExecSandbox workspace:default sandbox:0a418c1d-a3e0-492c-9e4d-4111584bce28 exec:4df01562-b8c1-413e-b723-1da6504a4256]
OCSF API:DELETE [INFO] user:openshell-client from 127.0.0.1:55646 [op:/openshell.v1.OpenShell/DeleteSandbox workspace:default sandbox:0a418c1d-a3e0-492c-9e4d-4111584bce28 reason:accepted]
OCSF API:DELETE [INFO] user:openshell-client from 127.0.0.1:39332 [op:/openshell.v1.OpenShell/DeleteSandbox workspace:default sandbox:audit reason:no_op:already_absent]
```

Each line says the activity (`CREATE`, `UPDATE`, `DELETE`, `OTHER` for an exec), its
severity, who did it (the mTLS client identity), from which address, the gRPC operation, and
what it touched: workspace, sandbox, exec channel, setting, policy hash. A delete also says
how it went (`reason:accepted`). Reads are not recorded; changes are.

## 2. Add detail with a drop-in config

By default the record leaves out two things an investigation often needs: the command an
`exec` ran, and the value a setting was set to. Both can carry secrets (an `Authorization`
header typed on a command line), so they are off until you turn them on.

Since 0.1.12 you do not have to edit `gateway.toml` for that. The gateway also reads every
`*.toml` file in `~/.config/openshell/gateway.d/`, in name order, and merges each over the
base file. A drop-in holds only what it changes, so it is easy to add and to take away.
[`gateway-audit.toml`](gateway-audit.toml) turns on both captures and writes the gateway's
own OCSF events to a JSON-lines file:

```toml
[openshell]
version = 2

[openshell.gateway.audit]
capture_exec_command   = true
capture_setting_values = true

[openshell.gateway.ocsf_log]
path      = "@HOME@/.local/state/openshell/gateway-ocsf.jsonl"
rotation  = "daily"
max_files = 7
```

Install it with your home directory filled in, preflight, then restart:

```shell
mkdir -p ~/.config/openshell/gateway.d
sed "s#@HOME@#$HOME#" labs/21-gateway-audit-trail/gateway-audit.toml \
  > ~/.config/openshell/gateway.d/60-audit.toml
openshell-gateway config preflight
systemctl --user restart openshell-gateway
```

```text
config: merged /home/you/.config/openshell/gateway.d/60-audit.toml
```

Preflight with no `--path` checks the configuration the service will load: the base file (if
any) plus every drop-in, and lists what it merged. The service log says the same at startup
(`journalctl --user -u openshell-gateway -n 50 | grep drop-in`).

## 3. Make some changes

```shell
openshell sandbox create --name audit --from openshell-training/tools:0.1.12 --no-auto-providers --detach
openshell sandbox exec -n audit --no-login-shell -- sh -c 'echo hello from audit; exit 3'
openshell settings set audit --key ocsf_json_enabled --value true
openshell sandbox delete no-such-sandbox
```

## 4. The shorthand: who, from where, which operation, on what

```shell
journalctl --user -u openshell-gateway --since -2min | grep -oE 'OCSF API:[A-Z]+ .*' | tail -5
```

```text
OCSF API:DELETE [INFO] user:openshell-client from 127.0.0.1:39332 [op:/openshell.v1.OpenShell/DeleteSandbox workspace:default sandbox:audit reason:no_op:already_absent]
OCSF API:CREATE [INFO] user:openshell-client from 127.0.0.1:50654 [op:/openshell.v1.OpenShell/CreateSandbox workspace:default sandbox:534a1e18-25a3-4ef5-bf70-ec65d043158b]
OCSF API:OTHER [INFO] user:openshell-client from 127.0.0.1:36922 [op:/openshell.v1.OpenShell/ExecSandboxInteractive workspace:default sandbox:534a1e18-25a3-4ef5-bf70-ec65d043158b exec:9b9919e8-277a-43d6-914b-049eb95360d0]
OCSF API:UPDATE [INFO] user:openshell-client from 127.0.0.1:36924 [op:/openshell.v1.OpenShell/UpdateConfig workspace:default sandbox:audit setting:ocsf_json_enabled]
OCSF API:DELETE [INFO] user:openshell-client from 127.0.0.1:35764 [op:/openshell.v1.OpenShell/DeleteSandbox workspace:default sandbox:no-such-sandbox reason:no_op:already_absent]
```

The delete of a sandbox that does not exist still has a record, marked
`no_op:already_absent`: someone tried, and nothing changed.

## 5. The JSON file has the details

```shell
ls -l ~/.local/state/openshell/gateway-ocsf.jsonl
jq -c 'select(.class_uid == 6003) | {activity: .activity_name, op: .api.operation,
  resources: [.resources[] | {type, name, data}], status_detail}' \
  ~/.local/state/openshell/gateway-ocsf.jsonl | tail -4
```

```text
-rw------- 1 you you 30707 Dec 19 01:13 /home/you/.local/state/openshell/gateway-ocsf.jsonl
{"activity":"Create","op":"CreateSandbox","resources":[{"type":"workspace","name":"default","data":null},{"type":"sandbox","name":"audit","data":null}],"status_detail":null}
{"activity":"Other","op":"ExecSandboxInteractive","resources":[{"type":"workspace","name":"default","data":null},{"type":"sandbox","name":"audit","data":null},{"type":"exec","name":null,"data":{"command":["sh","-c","echo hello from audit; exit 3"]}}],"status_detail":null}
{"activity":"Update","op":"UpdateConfig","resources":[{"type":"workspace","name":"default","data":null},{"type":"sandbox","name":"audit","data":null},{"type":"setting","name":"ocsf_json_enabled","data":{"value":true}}],"status_detail":null}
{"activity":"Delete","op":"DeleteSandbox","resources":[{"type":"workspace","name":"default","data":null},{"type":"sandbox","name":"no-such-sandbox","data":null}],"status_detail":"no_op:already_absent"}
```

The exec record now carries the exact command, and the settings record carries the value.
Only your user can read the file (`-rw-------`): the service runs with `UMask=0077`. This file
is what you ship to a SIEM. It rotates daily and keeps seven files.

## 6. The other half: what ran inside

The gateway knows that an exec was requested. The supervisor knows what ran and how it ended:

```shell
openshell logs audit --since 5m --source sandbox | grep -oE 'PROC:[A-Z]+ .*' | tail -3
```

```text
PROC:LAUNCH [INFO] /usr/bin/bash(79)
PROC:LAUNCH [INFO] /usr/bin/bash(89)
PROC:TERMINATE [INFO] /usr/bin/bash(89) [exit:3]
```

The first launch is the sandbox's own main process; the second is the exec, and its
`PROC:TERMINATE` has the exit code (`exit:3`). The numbers are the real process IDs. Together
the gateway's record and the supervisor's answer "who ran what, and what happened".

## 7. Clean up

Take the drop-in away and restart; the gateway is back to its defaults. The JSON file stays
until you delete it:

```shell
openshell sandbox delete audit
rm ~/.config/openshell/gateway.d/60-audit.toml ~/.local/state/openshell/gateway-ocsf.jsonl
systemctl --user restart openshell-gateway
```

## Watch the solution

Every step of this lab, typed and run against a real gateway:

```shell
make replay LAB=21          # scriptreplay (util-linux, preinstalled)
make replay-cast LAB=21     # asciinema
labs/21-gateway-audit-trail/solution.sh   # replay it live against your own gateway (PAUSE=0 for full speed)
```

## Check your work

The checks install the drop-in, restart the gateway, and put back what was there before:

```shell
bats labs/21-gateway-audit-trail/test.bats
```

**Next:** [Lab 22 — Persistent workspaces and image updates](../22-persistent-workspaces/README.md)
