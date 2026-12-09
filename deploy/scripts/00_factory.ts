import type { DeployFunction } from "hardhat-deploy/types";

import {
  deployDirect,
  saveAbiOnly,
  saveDeployedContract,
} from "../utils/deployment";

const FACTORY_VIEW_ABI = [
  "function registry() view returns (address)",
  "function implementation() view returns (address)",
] as const;

/**
 * Deploy CampaignFactory only.
 *
 * The factory constructor creates:
 * - shared PositionRegistry (mPOS)
 * - Campaign implementation (EIP-1167 clone source)
 *
 * Individual campaigns are created later via factory.create / createDeterministic
 * (dapp or a separate script), not in this deploy.
 */
const func: DeployFunction = async (hre) => {
  const { deployer } = await hre.getNamedAccounts();
  const result = await deployDirect(hre, "CampaignFactory", "CampaignFactory", deployer, []);

  const factory = new hre.ethers.Contract(
    result.deployment.address,
    FACTORY_VIEW_ABI,
    hre.ethers.provider,
  );
  const [registryAddress, implementationAddress] = await Promise.all([
    factory.registry() as Promise<string>,
    factory.implementation() as Promise<string>,
  ]);

  const registryArtifact = await hre.deployments.getArtifact("PositionRegistry");
  const campaignArtifact = await hre.deployments.getArtifact("Campaign");

  await saveDeployedContract(hre, "PositionRegistry", registryArtifact, registryAddress, {
    factory: result.deployment.address,
  });
  await saveDeployedContract(
    hre,
    "CampaignImplementation",
    campaignArtifact,
    implementationAddress,
    { factory: result.deployment.address },
  );
  // ABI-only export for EIP-1167 Campaign clones (address filled in by the dapp per campaign).
  await saveAbiOnly(hre, "Campaign", campaignArtifact);

  hre.deployments.log(`CampaignFactory: ${result.action} (${result.deployment.address})`);
  hre.deployments.log(`PositionRegistry: ${registryAddress}`);
  hre.deployments.log(`CampaignImplementation: ${implementationAddress}`);
};

func.tags = ["CampaignFactory", "Factory"];
export default func;
