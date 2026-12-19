# Lab 22 (bonus) — Persistent workspaces and in-place image updates

**Goal:** keep a sandbox's `/sandbox` in a Docker volume, then move the sandbox to a new image
without losing its ID or its files.
**Time:** ~20 minutes. **Prerequisite:** Labs 03 and 15.

## What changed in 0.1.10

Docker gateways can give new sandboxes a **persistent workspace**: `/sandbox` lives in a named
Docker volume that the driver owns, not in the container's writable layer. A **stopped**
sandbox can then take a new image, keeping its sandbox ID and that volume. This is how you
upgrade an agent's image without throwing away its work.

Both are off by default, and both are gateway settings. On 0.1.12, image updates also need
`enable_sandbox_updates`; from 0.1.13 they are always on.

There is no `openshell sandbox update` command yet. The update is a gRPC call
(`SandboxUpdates/UpdateSandbox`), and this lab makes it with the Python SDK's generated
client.

## 1. Two versions of one agent image

[`Dockerfile`](Dockerfile) builds on the tools image (Lab 03) and writes a version marker.
It also sets the two things an image update on Docker needs that the tools image lacks:
a **numeric** `USER` that matches the identity the sandbox was created with, and
`WORKDIR /sandbox`.

```shell
docker build -q --build-arg AGENT_VERSION=v1 -t openshell-training/lab22-agent:v1 labs/22-persistent-workspaces
docker build -q --build-arg AGENT_VERSION=v2 -t openshell-training/lab22-agent:v2 labs/22-persistent-workspaces
```

## 2. Turn the features on with a drop-in

[`gateway-updates.toml`](gateway-updates.toml) is a `gateway.d` drop-in (Lab 21):

```toml
[openshell]
version = 2

[openshell.gateway]
# Allow SandboxUpdates/UpdateSandbox. Always on from 0.1.13; needed here.
enable_sandbox_updates = true

[openshell.drivers.docker]
# New sandboxes keep /sandbox in a named Docker volume that the driver owns.
# Existing sandboxes are not migrated.
persist_workspace = true
```

```shell
mkdir -p ~/.config/openshell/gateway.d
cp labs/22-persistent-workspaces/gateway-updates.toml ~/.config/openshell/gateway.d/70-updates.toml
openshell-gateway config preflight
systemctl --user restart openshell-gateway
```

Only sandboxes created **after** the restart get a volume. Existing ones are not migrated.

## 3. A sandbox on v1, with some work in it

```shell
openshell sandbox create --name keep --from openshell-training/lab22-agent:v1 --no-auto-providers --detach
openshell sandbox exec -n keep --no-login-shell -- sh -c \
  'cat /usr/share/lab22/VERSION; echo "notes from v1" > /sandbox/notes.txt; pwd; ls /sandbox'
docker volume ls --format '{{.Name}}' | grep openshell-workspace
openshell sandbox get keep | grep -E '^  (Id|Phase):'
```

```text
v1
/sandbox
notes.txt
openshell-workspace-c4ffaeac06da3be67706abc0b12b10c9
  Id: 2f3adbce-df3e-4803-a46f-672a90809026
  Phase: Ready
```

The driver created that volume for this sandbox and mounted it at `/sandbox`.

## 4. Update the image

[`update_image.py`](update_image.py) reads the sandbox, then asks for the new image with the
`resource_version` it read. The update is conditional: if someone changed the sandbox in
between, it fails with `ABORTED` instead of overwriting their change. It uses the same
gateway and mTLS files as the CLI. Set up the SDK as in Lab 15:

```shell
python3 -m venv /tmp/lab22-venv && /tmp/lab22-venv/bin/pip install -q --disable-pip-version-check openshell==0.1.12
/tmp/lab22-venv/bin/python labs/22-persistent-workspaces/update_image.py keep openshell-training/lab22-agent:v2
```

```text
sandbox keep id=2f3adbce-df3e-4803-a46f-672a90809026 image=openshell-training/lab22-agent:v1 resource_version=14
refused: FAILED_PRECONDITION: sandbox must be Stopped before updating its configuration
```

A running sandbox is refused. Stop it, update, start:

```shell
openshell sandbox stop keep      # wait until `openshell sandbox get keep` says Phase: Stopped
/tmp/lab22-venv/bin/python labs/22-persistent-workspaces/update_image.py keep openshell-training/lab22-agent:v2
openshell sandbox start keep
```

```text
✓ Stopped sandbox keep
sandbox keep id=2f3adbce-df3e-4803-a46f-672a90809026 image=openshell-training/lab22-agent:v1 resource_version=18
updated keep id=2f3adbce-df3e-4803-a46f-672a90809026 image=openshell-training/lab22-agent:v2
✓ Started sandbox keep
```

## 5. Same ID, new image, same files

```shell
openshell sandbox get keep | grep -E '^  (Id|Phase):'
openshell sandbox exec -n keep --no-login-shell -- sh -c 'cat /usr/share/lab22/VERSION; cat /sandbox/notes.txt'
```

```text
  Id: 2f3adbce-df3e-4803-a46f-672a90809026
  Phase: Ready
v2
notes from v1
```

The image changed, and the ID and `/sandbox` did not. Everything outside `/sandbox` came
from the new image, so keep work an agent must not lose under `/sandbox`.

## 6. Clean up

Deleting the sandbox deletes its workspace volume too:

```shell
openshell sandbox delete keep
docker volume ls --quiet --filter name=openshell-workspace | wc -l   # 0
rm ~/.config/openshell/gateway.d/70-updates.toml && systemctl --user restart openshell-gateway
docker image rm openshell-training/lab22-agent:v1 openshell-training/lab22-agent:v2
rm -rf /tmp/lab22-venv
```

## Watch the solution

Every step of this lab, typed and run against a real gateway:

```shell
make replay LAB=22          # scriptreplay (util-linux, preinstalled)
make replay-cast LAB=22     # asciinema
labs/22-persistent-workspaces/solution.sh   # replay it live against your own gateway (PAUSE=0 for full speed)
```

## Check your work

The checks install the drop-in, restart the gateway, and put back what was there before:

```shell
bats labs/22-persistent-workspaces/test.bats
```

**Next:** this is the last lab. Back to [Lab 18](../18-cleanup/README.md) to clean up.
