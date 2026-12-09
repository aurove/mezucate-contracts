import type { DeployFunction } from "hardhat-deploy/types";

import { verificationEnabled, verifyAll, type VerifyRequest } from "../utils/verify";

const func: DeployFunction = async (hre) => {
  const requests: VerifyRequest[] = [];

  const factory = await hre.deployments.get("CampaignFactory");
  requests.push({
    name: "CampaignFactory",
    address: factory.address,
    contract: "src/CampaignFactory.sol:CampaignFactory",
    constructorArguments: factory.args ?? [],
    creationTransactionHash: factory.transactionHash,
  });

  const registry = await hre.deployments.getOrNull("PositionRegistry");
  if (registry?.address) {
    requests.push({
      name: "PositionRegistry",
      address: registry.address,
      contract: "src/PositionRegistry.sol:PositionRegistry",
      // PositionRegistry(factory) — constructor arg is the CampaignFactory address.
      constructorArguments: [factory.address],
    });
  }

  const implementation = await hre.deployments.getOrNull("CampaignImplementation");
  if (implementation?.address) {
    requests.push({
      name: "CampaignImplementation",
      address: implementation.address,
      contract: "src/Campaign.sol:Campaign",
      constructorArguments: [],
    });
  }

  await verifyAll(hre, requests);
};

func.tags = ["Verify"];
func.runAtTheEnd = true;
func.skip = async (hre) => !verificationEnabled(hre.network.name);
export default func;
