# Part 1: Local Ethereum Network Deployment

There are many tools that can spin up a local Ethereum network. Here are a few that I tested:

* [Kurtosis (Ethereum Package)](https://github.com/ethpandaops/ethereum-package)
* [Decker](https://github.com/flashbots/decker)

Both provide an abstraction layer that hides much of the complexity from the user, making it easy to spin up a network. However, modifying the deployment becomes more difficult because many configuration parameters are hidden, and updating them is not a trivial process.

In this example, only Docker will be used.

Download the `docker-compose.yml` file and run:

```shell
docker compose up -d
```

Once all containers are running, the network will begin producing blocks:

```shell
curl -s http://localhost:8547 \
  -H 'Content-Type: application/json' \
  --data '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' | jq

{
  "jsonrpc": "2.0",
  "id": 1,
  "result": "0xd"
}
```

This Docker Compose file sets up a fully functional private Ethereum Proof-of-Stake testnet on your machine.

It deploys a multi-node architecture using Reth for the execution layer and Lighthouse for the consensus layer, complete with validator keys and dedicated archive (RPC) nodes.

The services are:

#### 1. Network Initialization (`init-network`)

Generates the genesis state and cryptographic keys for the testnet.

#### 2. Primary Node Pair (Active Chain)

* `el-node` (Execution Layer): Runs the Reth execution client.
* `cl-node` (Consensus Layer): Runs the Lighthouse beacon node.

#### 3. Block Production (`validator`)

Acts as the network's validator and block proposer.

#### 4. Archive Node Pair (RPC)

* `el-archive`: A second Reth node that synchronizes historical execution data from `el-node`.
* `cl-archive`: A second Lighthouse beacon node configured to synchronize consensus data from `cl-node`.

# Part 2: Production Archive Node Configuration

Although Kubernetes is probably the best choice from a scalability and management perspective, archive/RPC nodes are often deployed directly on bare metal or EC2 instances with local NVMe storage for several reasons:

1. **Storage performance:** Archive nodes require local NVMe SSDs with very high IOPS.
2. **Hardware cost:** Bare metal is significantly cheaper than virtual machines for the required hardware (typically 3–16+ TB of storage and 32–128 GB of RAM).
3. **Network cost:** Most cloud providers charge for outbound (and sometimes inbound) traffic. P2P communication alone can consume several terabytes of network traffic per month.
4. **Compliance:** If the node is used for compliance or forensic workloads, deployment may need to satisfy local regulations or standards such as ISO/IEC 27037 (Digital Evidence Handling) or ISO/IEC 17025 (Laboratory Competence). Achieving certification in a dynamic Kubernetes environment is not always practical, whereas dedicated bare-metal deployments are generally easier to certify.

**Summary:** Running archive nodes on Kubernetes is entirely possible, but it is often preferable to use a dedicated bare-metal Kubernetes cluster if Kubernetes is required.

### Ansible
To deploy directly on bare metal without Kubernetes, Ansible can be used.

The Ansible role is located in `ansible/roles/ethereum_rpc`.

Example usage:

```yaml
---
- name: Deploy Ethereum RPC node
  hosts: ethereum_rpc
  become: true

  roles:
    - role: ethereum_rpc
```

### Deployed node compliance with the requirements

* **Full historical state enabled / No pruning:** In Reth, the base command `reth node` starts the client in archive mode by default.
Unlike other execution clients (such as Geth), Reth only enables pruning when explicit pruning flags (for example `--full`, `--minimal`, or `--prune`) are provided. By omitting these flags, pruning remains disabled and the full historical state is preserved.

* **JSON-RPC enabled:**  The `--http` and `--ws` flags enable the HTTP and WebSocket JSON-RPC servers.
The `--http.api` and `--ws.api` flags expose the required RPC namespaces.

* **Indexed for historical queries:** Reth automatically builds the indices required for historical account, storage, and transaction lookups as part of its normal pipeline.
As long as pruning is disabled, these indices remain intact, allowing efficient historical queries over the complete blockchain history.

### Molecule

The [Molecule test](https://github.com/BulatSaif/local-network/actions/runs/30528678454/job/90825540729#step:7:1) validates the Ansible role against a real local Ethereum network.

The Docker Compose environment from **Part 1** is used as the local Ethereum testnet. The `ethereum_rpc` Ansible role is then deployed to the same host and connected to the same Docker network, allowing the archive/RPC node to synchronize with the local testnet.
<img width="600" height="340" alt="image" src="https://github.com/user-attachments/assets/60cd953e-2adf-4412-b640-ca91b65b81f8" />
