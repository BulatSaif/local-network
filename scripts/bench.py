#!/usr/bin/env python3
"""Latency/throughput benchmark: Reth and Geth archive nodes, direct vs eRPC.

Each query is sent to:
  reth direct (:8547), eRPC pinned to Reth, geth direct (:8548),
  eRPC pinned to Geth, and eRPC with its normal routing.
Pinning uses eRPC's X-ERPC-Use-Upstream header, so "direct vs eRPC" compares
the same node. eRPC cache reads are skipped unless --cache is given.
eRPC requests use ERPC_TRUSTED_KEY (environment or .env); the trusted key has
no limit on light methods, so rate limits don't distort the results.

Usage:
  scripts/load.sh                       # once: deploy test contract + heavy txs
  scripts/bench.py light|heavy|tput|all --contract 0x... --block 0x14 [--cache]

--block should be a block that holds the load transactions (scripts/load.sh
prints the contract; find blocks with eth_getBlockByNumber).
Only the Python standard library is needed.
"""
import argparse
import http.client
import json
import os
import statistics
import time
from concurrent.futures import ThreadPoolExecutor

ERPC = ("localhost", 4000, "/main/evm/12345")
ENDPOINTS = {
    "reth direct": ("localhost", 8547, "/", {}),
    "erpc -> reth": (*ERPC, {"X-ERPC-Use-Upstream": "reth-archive"}),
    "geth direct": ("localhost", 8548, "/", {}),
    "erpc -> geth": (*ERPC, {"X-ERPC-Use-Upstream": "geth-archive"}),
    "erpc (routed)": (*ERPC, {}),
}
ERPC_EXTRA = {}


def call(conn, path, hdrs, method, params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params})
    t = time.perf_counter()
    conn.request("POST", path, body, {"Content-Type": "application/json", **hdrs})
    r = conn.getresponse()
    data = r.read()
    dt = (time.perf_counter() - t) * 1000
    err = json.loads(data).get("error")
    return dt, len(data), err, r.getheader("X-ERPC-Cache"), r.getheader("X-ERPC-Upstream")


def load_key():
    key = os.environ.get("ERPC_TRUSTED_KEY")
    env = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".env")
    if not key and os.path.exists(env):
        for line in open(env):
            if line.startswith("ERPC_TRUSTED_KEY="):
                key = line.split("=", 1)[1].strip()
    return key


def headers(port, hdrs):
    return {**hdrs, **(ERPC_EXTRA if port == ERPC[1] else {})}


def bench(name, method, params, n, only=None):
    print(f"\n### {name}  ({method}, n={n})")
    print(f"{'endpoint':15} {'p50 ms':>9} {'p95 ms':>9} {'mean ms':>9} {'bytes':>10}  notes")
    for ep, (host, port, path, hdrs) in ENDPOINTS.items():
        if only and not any(o in ep for o in only):
            continue
        hdrs = headers(port, hdrs)
        conn = http.client.HTTPConnection(host, port, timeout=300)
        lat, notes, size = [], set(), 0
        try:
            call(conn, path, hdrs, method, params)  # warm-up
            for _ in range(n):
                dt, size, err, cache, upstream = call(conn, path, hdrs, method, params)
                lat.append(dt)
                if err:
                    notes.add(f"ERR {str(err.get('message'))[:50]}")
                if cache:
                    notes.add(f"cache={cache}")
                if upstream and ep == "erpc (routed)":
                    notes.add(upstream)
        except Exception as e:  # noqa: BLE001 - report and continue
            notes.add(f"EXC {e}")
        if lat:
            lat.sort()
            p95 = lat[min(len(lat) - 1, int(len(lat) * 0.95))]
            print(f"{ep:15} {statistics.median(lat):9.2f} {p95:9.2f} "
                  f"{statistics.mean(lat):9.2f} {size:10}  {' '.join(sorted(notes))}")
        else:
            print(f"{ep:15} failed  {' '.join(notes)}")


def throughput(method, params, workers, seconds):
    print(f"\n### Throughput: {method}, {workers} concurrent clients, {seconds}s")
    for ep, (host, port, path, hdrs) in ENDPOINTS.items():
        hdrs = headers(port, hdrs)

        def worker(_):
            conn = http.client.HTTPConnection(host, port, timeout=30)
            ok = errors = 0
            end = time.time() + seconds
            while time.time() < end:
                try:
                    err = call(conn, path, hdrs, method, params)[2]
                    ok += 1
                    errors += bool(err)
                except Exception:  # noqa: BLE001
                    errors += 1
                    conn = http.client.HTTPConnection(host, port, timeout=30)
            return ok, errors

        with ThreadPoolExecutor(workers) as ex:
            res = list(ex.map(worker, range(workers)))
        print(f"{ep:15} {sum(r[0] for r in res) / seconds:8.0f} req/s   "
              f"errors={sum(r[1] for r in res)}")


def _raw(conn, method, params):
    conn.request("POST", "/", json.dumps({"jsonrpc": "2.0", "id": 1, "method": method,
                                          "params": params}),
                 {"Content-Type": "application/json"})
    return conn.getresponse().read()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("suite", choices=["light", "heavy", "tput", "all"])
    ap.add_argument("--contract", help="Load contract address (from scripts/load.sh)")
    ap.add_argument("--block", default="latest", help="block with load txs, hex (e.g. 0x14)")
    ap.add_argument("--cache", action="store_true", help="allow eRPC cache reads")
    ap.add_argument("--workers", type=int, default=32)
    ap.add_argument("--seconds", type=int, default=10)
    a = ap.parse_args()
    key = load_key()
    if not key:
        ap.error("ERPC_TRUSTED_KEY not set; run scripts/gen-erpc-keys.sh")
    ERPC_EXTRA["X-ERPC-Secret-Token"] = key
    if not a.cache:
        ERPC_EXTRA["X-ERPC-Skip-Cache-Read"] = "true"
    b, c = a.block, a.contract
    if a.suite in ("heavy", "all") and not c:
        ap.error("--contract is required for the heavy suite")

    if a.suite in ("light", "all"):
        bench("chain head", "eth_blockNumber", [], 300)
        bench("block header", "eth_getBlockByNumber", [b, False], 200)
        bench("full block with txs", "eth_getBlockByNumber", [b, True], 200)
        bench("block receipts", "eth_getBlockReceipts", [b], 50)
        if c:
            bench("historical storage read", "eth_getStorageAt", [c, "0x10", b], 200)
    if a.suite in ("heavy", "all"):
        conn = http.client.HTTPConnection("localhost", 8547, timeout=10)
        latest = json.loads(_raw(conn, "eth_blockNumber", []))["result"]
        bench("eth_getLogs, whole chain", "eth_getLogs",
              [{"fromBlock": "0x0", "toBlock": latest, "address": c}], 20)
        # burn(20000): ~15.6M gas, under the 16.7M per-call cap (EIP-7825).
        burn = "0x42966c68" + format(20000, "064x")
        bench("eth_call, CPU-heavy", "eth_call", [{"to": c, "data": burn}, "latest"], 30)
        bench("debug_traceBlock callTracer", "debug_traceBlockByNumber",
              [b, {"tracer": "callTracer"}], 20)
        bench("debug_traceBlock prestateTracer", "debug_traceBlockByNumber",
              [b, {"tracer": "prestateTracer"}], 10)
        bench("debug_traceBlock opcode-level", "debug_traceBlockByNumber",
              [b, {"disableStack": True, "disableMemory": True}], 3)
        bench("trace_block (Reth only)", "trace_block", [b], 20, only=["reth", "routed"])
    if a.suite in ("tput", "all"):
        throughput("eth_blockNumber", [], a.workers, a.seconds)
        throughput("eth_getBlockByNumber", [b, True], a.workers, a.seconds)


if __name__ == "__main__":
    main()
