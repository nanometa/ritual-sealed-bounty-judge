// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @notice Deploys the Required Track commit-reveal bounty contract.
/// @dev Reads the deployer key from the PRIVATE_KEY env var. Run with:
///      forge script script/Deploy.s.sol:DeployScript --rpc-url ritual --broadcast
contract DeployScript is Script {
    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        vm.startBroadcast(deployerPrivateKey);

        BountyJudge bountyJudge = new BountyJudge();
        console.log("BountyJudge deployed to:", address(bountyJudge));

        vm.stopBroadcast();
    }
}
