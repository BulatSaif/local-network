// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// Test contract for RPC benchmarks.
/// write(n): n new storage slots + n events -> heavy blocks for traces/logs.
/// burn(n):  n keccak rounds (view)        -> CPU-heavy eth_call.
contract Load {
    mapping(uint256 => uint256) public s;
    event E(uint256 indexed i, uint256 v);

    function write(uint256 n) external {
        uint256 b = s[0];
        for (uint256 i = 1; i <= n; i++) {
            s[b + i] = i;
            emit E(b + i, i);
        }
        s[0] = b + n;
    }

    function burn(uint256 n) external pure returns (bytes32 h) {
        for (uint256 i; i < n; i++) {
            h = keccak256(abi.encode(h, i));
        }
    }
}
