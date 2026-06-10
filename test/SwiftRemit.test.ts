import { expect } from "chai";
import { ethers } from "hardhat";
import { time } from "@nomicfoundation/hardhat-toolbox/network-helpers";
import { SwiftRemit, MockUSDC } from "../typechain-types";
import { SignerWithAddress } from "@nomicfoundation/hardhat-ethers/signers";

describe("SwiftRemit", () => {
  let swiftRemit: SwiftRemit;
  let usdc: MockUSDC;
  let owner: SignerWithAddress;
  let sender: SignerWithAddress;
  let agent: SignerWithAddress;
  let feeRecipient: SignerWithAddress;

  const PLATFORM_FEE_BPS = 100; // 1%
  const AGENT_STAKE = ethers.parseUnits("500", 6);
  const TRANSFER_AMOUNT = ethers.parseUnits("100", 6);

  beforeEach(async () => {
    [owner, sender, agent, feeRecipient] = await ethers.getSigners();

    const MockUSDC = await ethers.getContractFactory("MockUSDC");
    usdc = await MockUSDC.deploy();

    const SwiftRemit = await ethers.getContractFactory("SwiftRemit");
    swiftRemit = await SwiftRemit.deploy(
      await usdc.getAddress(),
      feeRecipient.address,
      PLATFORM_FEE_BPS
    );

    // Fund accounts
    await usdc.mint(sender.address, ethers.parseUnits("10000", 6));
    await usdc.mint(agent.address, ethers.parseUnits("10000", 6));

    // Approve
    await usdc.connect(sender).approve(await swiftRemit.getAddress(), ethers.MaxUint256);
    await usdc.connect(agent).approve(await swiftRemit.getAddress(), ethers.MaxUint256);
  });

  describe("Agent Registration", () => {
    it("registers an agent", async () => {
      await swiftRemit.registerAgent(agent.address, "Test Agent", ["NGN", "KES"], AGENT_STAKE);
      const a = await swiftRemit.getAgent(agent.address);
      expect(a.registered).to.be.true;
      expect(a.active).to.be.true;
      expect(a.name).to.equal("Test Agent");
    });

    it("reverts duplicate registration", async () => {
      await swiftRemit.registerAgent(agent.address, "Test Agent", ["NGN"], AGENT_STAKE);
      await expect(
        swiftRemit.registerAgent(agent.address, "Dup", ["NGN"], AGENT_STAKE)
      ).to.be.revertedWith("Already registered");
    });
  });

  describe("Transfer Lifecycle", () => {
    beforeEach(async () => {
      await swiftRemit.registerAgent(agent.address, "Agent1", ["NGN"], AGENT_STAKE);
    });

    it("creates a transfer and emits event", async () => {
      await expect(
        swiftRemit.connect(sender).createTransfer(TRANSFER_AMOUNT, "NGN", "0xRECIPIENT")
      )
        .to.emit(swiftRemit, "TransferCreated")
        .withArgs(1, sender.address, TRANSFER_AMOUNT, "NGN");

      const t = await swiftRemit.getTransfer(1);
      expect(t.status).to.equal(0); // Pending
      expect(t.grossAmount).to.equal(TRANSFER_AMOUNT);
    });

    it("agent claims and completes a transfer", async () => {
      await swiftRemit.connect(sender).createTransfer(TRANSFER_AMOUNT, "NGN", "0xRECIPIENT");
      await swiftRemit.connect(agent).claimTransfer(1);

      const fee = (TRANSFER_AMOUNT * BigInt(PLATFORM_FEE_BPS)) / BigInt(10000);
      const net = TRANSFER_AMOUNT - fee;

      const agentBalBefore = await usdc.balanceOf(agent.address);
      await swiftRemit.connect(agent).completeTransfer(1);
      const agentBalAfter = await usdc.balanceOf(agent.address);

      expect(agentBalAfter - agentBalBefore).to.equal(net);

      const feeRecipientBal = await usdc.balanceOf(feeRecipient.address);
      expect(feeRecipientBal).to.equal(fee);
    });

    it("sender refunds after timeout", async () => {
      await swiftRemit.connect(sender).createTransfer(TRANSFER_AMOUNT, "NGN", "0xRECIPIENT");
      await time.increase(25 * 60 * 60); // 25 hours

      const senderBalBefore = await usdc.balanceOf(sender.address);
      await swiftRemit.connect(sender).refundTransfer(1);
      const senderBalAfter = await usdc.balanceOf(sender.address);

      expect(senderBalAfter - senderBalBefore).to.equal(TRANSFER_AMOUNT);
    });

    it("reverts refund before timeout", async () => {
      await swiftRemit.connect(sender).createTransfer(TRANSFER_AMOUNT, "NGN", "0xRECIPIENT");
      await expect(swiftRemit.connect(sender).refundTransfer(1)).to.be.revertedWith(
        "Timeout not reached"
      );
    });

    it("raises a dispute", async () => {
      await swiftRemit.connect(sender).createTransfer(TRANSFER_AMOUNT, "NGN", "0xRECIPIENT");
      await swiftRemit.connect(agent).claimTransfer(1);
      await expect(swiftRemit.connect(sender).raiseDispute(1))
        .to.emit(swiftRemit, "TransferDisputed")
        .withArgs(1);
    });
  });

  describe("Fee Management", () => {
    it("owner can update fee", async () => {
      await swiftRemit.setFee(200);
      expect(await swiftRemit.platformFeeBps()).to.equal(200);
    });

    it("reverts fee above 5%", async () => {
      await expect(swiftRemit.setFee(501)).to.be.revertedWith("Fee exceeds max");
    });
  });
});
