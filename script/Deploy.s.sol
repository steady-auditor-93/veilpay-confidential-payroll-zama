// SPDX-License-Identifier: BSD-3-Clause-Clear
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {PayrollVault} from "../contracts/PayrollVault.sol";
import {TestUSDT} from "../contracts/TestUSDT.sol";

/// @notice Deploy TestUSDT + PayrollVault to BNB Smart Chain testnet
///         (chain 97) and mint demo USDT to the deployer (employer role).
///         Run:
///         forge script script/Deploy.s.sol --rpc-url https://bsc-testnet-dataseed.bnbchain.org --broadcast --private-key $DEPLOYER_KEY
contract Deploy is Script {
    function run() external returns (TestUSDT usdt, PayrollVault vault) {
        vm.startBroadcast();
        usdt = new TestUSDT();
        vault = new PayrollVault(usdt);
        usdt.mint(msg.sender, 1_000_000_000); // 1,000 tUSDT (6 decimals)
        vm.stopBroadcast();
        console.log("TestUSDT:", address(usdt));
        console.log("PayrollVault:", address(vault));
    }
}
