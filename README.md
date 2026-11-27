# Part 1: Local Ethereum Network Deployment

There are many tools that can spin up a local Ethereum network. Here are a few that I tested:

* [Kurtosis (Ethereum Package)](https://github.com/ethpandaops/ethereum-package)
* [Decker](https://github.com/flashbots/decker)

Both provide an abstraction layer that hides much of the complexity from the user, making it easy to spin up a network. However, modifying the deployment becomes more difficult because many configuration parameters are hidden, and updating them is not a trivial process.

In this example, only Docker will be used.

Clone the repository, create the eRPC API keys (written to `.env`, which is not committed) and start the network:

```shell
scripts/gen-erpc-keys.sh
docker compose up -d
```

Without the keys, every service except `erpc` starts; `erpc` refuses to start without them.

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
* `cl-archive`: A second Lighthouse beacon node configured to synchronize consensus data from `cl-node`. It runs as a supernode (`--supernode`): it keeps all data columns from genesis, so a node that joins later (e.g. the Ansible role in the Molecule test) can sync from it.

#### 5. Second Archive Node Pair (client diversity)

* `el-geth-archive`: A Geth node running in archive mode (`--gcmode archive --state.scheme hash`), peered with both Reth nodes.
* `cl-teku-archive`: A Teku beacon node in archive storage mode (`--data-storage-mode archive`), peered with both Lighthouse nodes.

Every node peers with every other node of the same layer (3 execution peers, 3 consensus peers).

##### Why Geth + Teku

* **Client diversity:** A bug in one client implementation can fork or halt a network that relies on it alone. Running a second, independent implementation on each layer shows whether both clients agree on the same chain (same block hashes, same head), the way a real multi-client network does.
* **Different codebase and language:** Reth and Lighthouse are both written in Rust. Geth (Go, Ethereum Foundation) and Teku (Java, Consensys) are developed by different teams in different languages, so they share no code with the existing pair and are unlikely to share the same bugs.
* **Production use:** Geth is the most widely deployed execution client. Teku is not the most popular consensus client: Lighthouse and Prysm have larger shares, and Teku is roughly third (around 10–15% of mainnet nodes, depending on the source). It was chosen mainly for diversity: Lighthouse is already the majority client, and client-diversity guidance recommends that no client run more than ~33% of the network. Teku is still a mature, production-grade client, built by Consensys for institutional staking and used by large staking providers.
* **Native archive support:** Geth has a built-in archive mode (`--gcmode archive`), and Teku has an archive storage mode (`--data-storage-mode archive`), so both fit the archive/RPC role without extra tooling.
* **Interop coverage:** The pair exercises cross-client paths that a single-vendor setup never hits: Geth ↔ Reth `devp2p` sync, Teku ↔ Lighthouse `libp2p` gossip and sync, and Teku ↔ Geth over the Engine API.

Other combinations (e.g. Nethermind/Besu/Erigon with Prysm/Nimbus/Lodestar) would work the same way; Geth + Prysm would match the most common real-world setup more closely, but both are written in Go; Geth + Teku give three different languages (Rust, Go, Java) across the network.

**Why not Prysm:** Prysm fixes the consensus preset when the binary is compiled, and official Prysm releases are built only for the `mainnet` preset. This testnet uses the `minimal` preset (`PRESET_BASE: minimal`) for fast epochs and finality, so a release Prysm fails to load the genesis state (`incorrect size`). Running Prysm here would need either an unreleased minimal-preset development build (`ethpandaops/prysm-beacon-chain:develop-minimal-*`) or switching the whole network to the `mainnet` preset (32-slot epochs, slower finality). Teku and Lighthouse choose the preset at runtime, so their official releases work on this network.

#### Endpoints

| Service | Port on host |
|---|---|
| `el-node` JSON-RPC / WS | 8545 / 8546 |
| `el-archive` JSON-RPC (Reth) | 8547 |
| `el-geth-archive` JSON-RPC (Geth) | 8548 |
| `cl-node` Beacon API | 5052 |
| `cl-teku-archive` Beacon API | 5054 |
| `erpc` load-balanced JSON-RPC (both archive nodes) | 4000 (`/main/evm/12345`) |
| `erpc` Prometheus metrics | 4001 |

Check peers:

```shell
curl -s localhost:8548 -H 'Content-Type: application/json' \
  --data '{"jsonrpc":"2.0","method":"net_peerCount","params":[],"id":1}'
curl -s localhost:5054/eth/v1/node/peer_count
```

#### 6. RPC Load Balancer (`erpc`)

[eRPC](https://github.com/erpc/erpc) sits in front of the two archive execution nodes (`el-archive` / Reth and `el-geth-archive` / Geth) and exposes a single endpoint:

```shell
source .env
curl -s -i http://localhost:4000/main/evm/12345 -H 'Content-Type: application/json' \
  -H "X-ERPC-Secret-Token: $ERPC_PUBLIC_KEY" \
  --data '{"jsonrpc":"2.0","method":"eth_getBlockByNumber","params":["latest",false],"id":1}'
```

Every request needs an API key, in the `X-ERPC-Secret-Token` header or the `?secret=` query parameter. The `X-ERPC-Upstream` response header shows which node served the request. Config: [`erpc/erpc.yaml`](erpc/erpc.yaml).

**Why eRPC instead of nginx/HAProxy:** it understands Ethereum JSON-RPC. It tracks each node's block height and excludes nodes that lag the tip (≥16 blocks or ≥30s), retries a failed call on the other node, hedges slow calls (e.g. heavy `debug_*` traces) to both nodes, and caches finalized data, which never changes. A generic HTTP load balancer can't tell a lagging node or an empty result from a valid answer.

**Configuration notes:**

* **Load balancing:** eRPC's default policy sends all traffic to the fastest node and keeps the other as a fallback. The config keeps the default health and lag exclusions, then routes per method:
  * **Heavy methods** (`eth_getLogs`, `eth_getBlockReceipts`, `eth_call`, `eth_estimateGas`, `debug_*`, `trace_*`) go to Reth first, with Geth as the fallback. On this network Reth is ~8× faster on `eth_getLogs`, ~4× on receipts, and ~3.5× on opcode-level traces and `eth_call` (see benchmark below).
  * **All other methods** rotate the primary node every 5 seconds, so both nodes share the traffic. Rotation is per 5s tick, not per request.
* **Hedging:** a request that takes more than 2s is also sent to the other node. `debug_*` and `trace_*` are excluded, because a slow trace is slow by design and hedging it would run the same expensive work on both nodes.
* **`trace_*` goes to Reth only:** Geth has no Parity-style `trace_*` API (it provides `debug_trace*` instead), so `trace_*` is excluded on the Geth upstream. If Reth is down, `trace_*` calls fail.
* **Compression:** eRPC asks the nodes for uncompressed responses (`Accept-Encoding: identity`). By default its HTTP client requests gzip, and Reth's compression made eRPC 3–4.5× slower than a direct call on large responses (see benchmark below).
* **Caching:** only finalized data is cached (in memory); requests for recent blocks always reach a node.
* **Startup:** `erpc` starts only when both archive nodes are healthy, meaning they serve a finalized block. On a fresh chain this takes about 4 minutes. eRPC polls each node for its finalized block and stops polling after 10 failures; when it started before the chain had finality, it never learned the finalized block and the cache stayed disabled until eRPC was restarted.
* **Empty results:** eRPC treats some empty results (e.g. `eth_getBlockReceipts` for a block without transactions) as possibly missing data and keeps trying for ~2s before returning `[]`.
* **WebSocket:** eRPC is used here as an HTTP JSON-RPC proxy. For `eth_subscribe`, connect to a node's WebSocket port directly (`el-node`: 8546).

**Test results** (40–50 requests per test at ~2 req/s):

| Test | Result |
|---|---|
| Both nodes healthy | Traffic split ~50/50 (e.g. 22 Geth / 18 Reth, 23 / 24) |
| Stop Reth under load | 50/50 requests succeeded, Geth took over immediately |
| Stop Geth under load | 49/49 requests succeeded, Reth took over immediately |
| `trace_block` while both are up | 12/12 served by Reth |
| `trace_block` while Reth is down | Fails (expected: no other node supports it) |
| Restart a stopped node | Rejoins the rotation once it catches up with the chain |

A node that was just restarted is excluded until it catches up with the tip. If the other node fails during that window, requests fail until one of them is healthy again.

With Reth stopped, heavy methods fall back to Geth: 30/30 `eth_getLogs` requests succeeded.

#### Security (eRPC)

eRPC is the only endpoint meant for clients; its ports are bound to `127.0.0.1`. Its config:

| Control | Setting |
|---|---|
| API keys | Two keys from `.env`: `ERPC_PUBLIC_KEY` and `ERPC_TRUSTED_KEY`. Requests without a valid key get `unauthorized`. |
| Method allowlist | Public key: `eth_*`, `net_version`, `net_listening`, `web3_clientVersion`. Trusted key: the same plus `debug_trace*` and `trace_*`. Everything else (`admin_*`, `txpool_*`, `personal_*`, `debug_setHead`, ...) is rejected, also inside batches. |
| Rate limits (per key, shared by its clients) | Public: 100 req/s total, `eth_getLogs` 10/s, `eth_call`/`eth_estimateGas` 30/s. Trusted: light methods unlimited, `debug_*`/`trace_*` 50/s, `eth_getLogs` 100/s. |
| `eth_getLogs` caps | At most 10,000 blocks, 10 addresses and 4 topics per request. |
| Error details | Hidden (`includeErrorDetails: false`); clients see only code and message. |
| Cache | Limited to 10,000 items / 1 GB. |
| CORS | Not enabled, so browser pages on other origins can't call eRPC. |

All of these except the cache limit (only checked by `erpc validate`) were tested against the running network.

eRPC 0.5.0 can't do the following; they need a reverse proxy in front of eRPC (not set up yet, as this is a local network):

* TLS.
* Request body size limit: eRPC accepted a 60 MB request.
* Batch size limit: eRPC accepted a batch of 1,000 calls.
* Checking the `tracer` parameter of `debug_trace*`: eRPC doesn't look at request parameters, so a trusted key can send a custom JavaScript tracer (Geth runs it). That's why tracing is limited to the trusted key.

Note: `ignoreMethods` on an upstream only steers routing. With no eligible upstream, eRPC still forwards the call, so method blocking has to be set on the API keys.

The node ports (8545–8548, 5052, 5054) are still published on all interfaces for direct access during development.

#### Checks and benchmarks (`scripts/`)

```shell
scripts/gen-erpc-keys.sh   # once: eRPC API keys in .env (the scripts below use ERPC_TRUSTED_KEY)
scripts/compare-nodes.sh   # all EL nodes: same block hash + stateRoot for every block; all CL nodes: same head
scripts/load.sh            # deploy scripts/load/Load.sol, send 40 heavy txs; prints the bench.py command below
scripts/bench.py all --contract <address> --block <hex block with load txs>
```

`bench.py` sends each query to Reth and Geth directly and through eRPC (pinned to each node with the `X-ERPC-Use-Upstream` header, so the comparison is like for like). eRPC cache reads are skipped unless `--cache` is given.

**Benchmark results** (median ms, cache bypassed, 4 vCPUs; block with 11 txs, 2,200 storage writes and 2,200 events):

| Query | Reth | eRPC→Reth | Geth | eRPC→Geth |
|---|---|---|---|---|
| `eth_blockNumber` | 0.25 | 0.63 | 0.43 | 0.69 |
| `eth_getBlockByNumber` | 0.30 | 1.20 | 0.37 | 1.27 |
| `eth_getBlockReceipts` (1.2 MB) | 4.9 | 9.5 | 19.0 | 24.1 |
| `eth_getLogs`, 8,800 logs (4.5 MB) | 17 | 31 | 138 | 164 |
| `eth_call`, 15.6M gas of computation | 9.1 | 14.7 | 32.4 | 32.0 |
| `debug_traceBlock` callTracer | 12.9 | 11.6 | 17.6 | 17.5 |
| `debug_traceBlock` prestateTracer | 13.3 | 14.3 | 35.0 | 35.9 |
| `debug_traceBlock` opcode-level (62–69 MB) | 481 | 881 | 1,698 | 1,850 |
| `trace_block` | 11.6 | 12.7 | – | – |

* **eRPC overhead:** ~0.4–0.9 ms on small calls; on large responses eRPC→Reth takes ~1.3–1.9× the direct time (it reads and processes every response). The opcode-level trace varied between 1.3× and 1.8× across runs.
* **Compression fix:** eRPC's HTTP client asks the nodes for gzip by default, and Reth then compresses every response (a 69 MB trace took 1.3 s instead of 0.4 s with plain curl). The config now sends `Accept-Encoding: identity` to the nodes. eRPC→Reth before and after the fix, measured side by side (interleaved requests, median):

  | Query | Direct Reth | eRPC before | eRPC after |
  |---|---|---|---|
  | `eth_blockNumber` | 0.35 ms | 0.65 ms (1.8×) | 0.63 ms (1.8×) |
  | `eth_getBlockByNumber` (2.5 KB) | 0.39 ms | 1.44 ms (3.7×) | 1.23 ms (3.1×) |
  | `eth_getBlockReceipts` (1.2 MB) | 5.0 ms | 14.5 ms (2.9×) | 9.4 ms (1.9×) |
  | `eth_getLogs` (4.5 MB) | 16.8 ms | 55.2 ms (3.3×) | 31.4 ms (1.9×) |
  | `debug_traceBlock` opcode-level (69 MB) | 449 ms | 2,035 ms (4.5×) | 704 ms (1.6×) |

  Geth's compression is cheap (+9% on `eth_getLogs`), so Geth gained little.
* Tested and ruled out as causes of the overhead: the finalized-data cache (writes on a miss) and eRPC's integrity checks; disabling either made no measurable difference.
* A cache hit on finalized data removes most of that cost: the 4.5 MB `eth_getLogs` took 19 ms and the 69 MB trace 514 ms.
* Throughput with 32 concurrent clients: ~3,550 req/s direct vs ~2,600–2,850 req/s through eRPC (`eth_blockNumber`; limited partly by the Python client).
* Reth adds a `blockTimestamp` field to transactions; Geth does not. Responses through eRPC can therefore differ slightly depending on which node served them.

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
