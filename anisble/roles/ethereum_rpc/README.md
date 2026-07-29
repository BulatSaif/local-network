# Ethereum RPC Node Ansible Role

An Ansible role for deploying an Ethereum full RPC node using Docker.

The role orchestrates both sides of the Ethereum node:

* **Execution Layer (EL):** [Reth](https://github.com/paradigmxyz/reth)
* **Consensus Layer (CL):** [Lighthouse](https://github.com/sigp/lighthouse)
* **Deployment:** Docker containers connected through a shared Docker network
* **Upstream Ansible roles:** `ethpandaops.general.reth` and `ethpandaops.general.lighthouse`


## Requirements

You'll need docker on the target system. Make sure to install it upfront.


## Role Variables
Default variables are defined in [defaults/main.yaml](defaults/main.yaml)

You can also overwrite any of the default variables used by the specific `ethpandaops.general.reth` and `ethpandaops.general.lighthouse` client roles variables.

*  [lighthouse/defaults/main.yaml](https://github.com/ethpandaops/ansible-collection-general/blob/master/roles/lighthouse/defaults/main.yaml)
*  [reth/defaults/main.yaml](https://github.com/ethpandaops/ansible-collection-general/blob/master/roles/reth/defaults/main.yaml)


## Example Playbook

A minimal example:

```yaml
---
- name: Deploy Ethereum RPC node
  hosts: ethereum_rpc
  become: true

  roles:
    - role: ethereum_rpc
```

## Example: Custom Configuration

The clients and ports can be customized using role variables:

```yaml
---
- name: Deploy Ethereum RPC node
  hosts: ethereum_rpc
  become: true

  roles:
    - role: ethereum_rpc
      vars:
        ethereum_rpc_docker_network_name: ethereum
        ethereum_rpc_announced_ip: "{{ ansible_host }}"
        ethereum_rpc_images_always_pull: true

        ethereum_rpc_el_container_image: ghcr.io/paradigmxyz/reth:v2.4.1
        ethereum_rpc_el_command_extra_args:
          - "--full"

        ethereum_rpc_cl_container_image: sigp/lighthouse:v8.2.0
        ethereum_rpc_cl_checkpoint_sync_enabled: true
```

## Molecule Testing

The role includes a Molecule scenario named `default`.

The scenario uses the Docker driver and runs the test instance using Docker-in-Docker:

```yaml
driver:
  name: docker
```

The test workflow consists of:

1. Starting a Docker-in-Docker test container.
2. Installing Python and Docker-related Python packages.
3. Starting a local Ethereum testnet using the project's `docker-compose.yml`.
4. Deploying the `ethereum_rpc` role.
5. Waiting for the node to start.
6. Calling the Reth JSON-RPC endpoint.
7. Verifying that `eth_blockNumber` returns a non-zero block number.

Run the Molecule scenario with:

```bash
molecule test
```

To run only the converge phase:

```bash
molecule converge
```

To run verification:

```bash
molecule verify
```
