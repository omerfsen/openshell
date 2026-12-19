"""Change the image of a stopped sandbox, keeping its ID and /sandbox.

There is no `openshell sandbox update` command and no curated SDK method, so
this calls the separate openshell.v1.SandboxUpdates service through the
generated gRPC stub that ships in the `openshell` Python package.

Usage: update_image.py <sandbox> <image>
"""
import sys

import grpc
from openshell import SandboxClient
from openshell._proto import datamodel_pb2, openshell_pb2, openshell_pb2_grpc


def main() -> int:
    name, image = sys.argv[1], sys.argv[2]
    scope = datamodel_pb2.WorkspaceSelector(workspace="default")
    with SandboxClient.from_active_cluster() as client:
        # Same gateway connection and mTLS files as the CLI.
        stub = openshell_pb2_grpc.OpenShellStub(client._channel)
        updates = openshell_pb2_grpc.SandboxUpdatesStub(client._channel)

        current = stub.GetSandbox(
            openshell_pb2.GetSandboxRequest(workspace_scope=scope, name=name)
        ).sandbox
        version = current.metadata.resource_version
        print(f"sandbox {name} id={current.metadata.id} image={current.spec.template.image} resource_version={version}")

        # The update is conditional: it fails with ABORTED if the sandbox
        # changed since we read it. The sandbox must be stopped.
        try:
            response = updates.UpdateSandbox(
                openshell_pb2.UpdateSandboxRequest(
                    workspace_scope=scope,
                    name=name,
                    image=image,
                    expected_resource_version=version,
                )
            )
        except grpc.RpcError as err:
            print(f"refused: {err.code().name}: {err.details()}", file=sys.stderr)
            return 1
        updated = response.sandbox
        print(f"updated {name} id={updated.metadata.id} image={updated.spec.template.image}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
