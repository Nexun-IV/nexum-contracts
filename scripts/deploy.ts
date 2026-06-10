import { ethers } from "hardhat";

async function main() {
  const [deployer] = await ethers.getSigners();
  console.log("Deploying with:", deployer.address);

  const network = await ethers.provider.getNetwork();
  const isLocal = network.chainId === 31337n;

  let usdcAddress: string;

  if (isLocal) {
    const MockUSDC = await ethers.getContractFactory("MockUSDC");
    const usdc = await MockUSDC.deploy();
    await usdc.waitForDeployment();
    usdcAddress = await usdc.getAddress();
    console.log("MockUSDC deployed to:", usdcAddress);
  } else {
    // Sepolia USDC: 0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238
    // Polygon Amoy: update accordingly
    usdcAddress = process.env.USDC_ADDRESS!;
    if (!usdcAddress) throw new Error("USDC_ADDRESS not set");
  }

  const feeRecipient = process.env.FEE_RECIPIENT || deployer.address;
  const platformFeeBps = 100; // 1%

  const SwiftRemit = await ethers.getContractFactory("SwiftRemit");
  const swiftRemit = await SwiftRemit.deploy(usdcAddress, feeRecipient, platformFeeBps);
  await swiftRemit.waitForDeployment();

  const contractAddress = await swiftRemit.getAddress();
  console.log("SwiftRemit deployed to:", contractAddress);
  console.log("Fee:", platformFeeBps, "bps");
  console.log("Fee recipient:", feeRecipient);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
