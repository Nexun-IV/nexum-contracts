// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";

/**
 * @title SwiftRemit
 * @notice Escrow-based cross-border remittance using USDC stablecoin.
 *         Senders lock USDC in escrow; registered agents claim and fulfill
 *         fiat payouts; the contract releases funds to agents upon confirmation.
 */
contract SwiftRemit is Ownable, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    // ─── Constants ────────────────────────────────────────────────────────────

    uint256 public constant BASIS_POINTS = 10_000;
    uint256 public constant MAX_FEE_BPS = 500; // 5% ceiling
    uint256 public constant ESCROW_TIMEOUT = 24 hours;

    // ─── State ────────────────────────────────────────────────────────────────

    IERC20 public immutable usdc;

    uint256 public platformFeeBps; // e.g. 100 = 1%
    address public feeRecipient;
    uint256 public transferCounter;

    struct Agent {
        bool registered;
        bool active;
        string name;
        string[] supportedCurrencies; // e.g. ["NGN","KES"]
        uint256 totalSettled;
        uint256 stake; // USDC staked as collateral
    }

    struct Transfer {
        address sender;
        address agent;
        uint256 grossAmount;  // USDC locked (including fee)
        uint256 netAmount;    // USDC agent receives after fee
        uint256 fee;
        string targetCurrency;
        string recipientDetails; // off-chain reference (hashed or encrypted)
        uint256 createdAt;
        TransferStatus status;
    }

    enum TransferStatus {
        Pending,   // locked, waiting for agent
        Claimed,   // agent accepted
        Completed, // fiat paid, funds released to agent
        Refunded,  // timed-out or cancelled
        Disputed
    }

    mapping(address => Agent) public agents;
    mapping(uint256 => Transfer) public transfers;
    address[] private agentList;

    // ─── Events ───────────────────────────────────────────────────────────────

    event AgentRegistered(address indexed agent, string name);
    event AgentDeactivated(address indexed agent);
    event AgentStakeUpdated(address indexed agent, uint256 newStake);

    event TransferCreated(
        uint256 indexed transferId,
        address indexed sender,
        uint256 grossAmount,
        string targetCurrency
    );
    event TransferClaimed(uint256 indexed transferId, address indexed agent);
    event TransferCompleted(uint256 indexed transferId, address indexed agent, uint256 netAmount);
    event TransferRefunded(uint256 indexed transferId, address indexed sender);
    event TransferDisputed(uint256 indexed transferId);

    event FeeUpdated(uint256 newFeeBps);
    event FeeRecipientUpdated(address newRecipient);

    // ─── Constructor ──────────────────────────────────────────────────────────

    constructor(
        address _usdc,
        address _feeRecipient,
        uint256 _platformFeeBps
    ) Ownable(msg.sender) {
        require(_usdc != address(0), "Invalid USDC address");
        require(_feeRecipient != address(0), "Invalid fee recipient");
        require(_platformFeeBps <= MAX_FEE_BPS, "Fee exceeds max");

        usdc = IERC20(_usdc);
        feeRecipient = _feeRecipient;
        platformFeeBps = _platformFeeBps;
    }

    // ─── Agent Management ─────────────────────────────────────────────────────

    function registerAgent(
        address _agent,
        string calldata _name,
        string[] calldata _supportedCurrencies,
        uint256 _stakeAmount
    ) external onlyOwner {
        require(!agents[_agent].registered, "Already registered");
        require(_stakeAmount > 0, "Stake required");

        usdc.safeTransferFrom(_agent, address(this), _stakeAmount);

        agents[_agent] = Agent({
            registered: true,
            active: true,
            name: _name,
            supportedCurrencies: _supportedCurrencies,
            totalSettled: 0,
            stake: _stakeAmount
        });
        agentList.push(_agent);

        emit AgentRegistered(_agent, _name);
    }

    function deactivateAgent(address _agent) external onlyOwner {
        require(agents[_agent].registered, "Not registered");
        agents[_agent].active = false;
        emit AgentDeactivated(_agent);
    }

    function topUpStake(uint256 _amount) external {
        require(agents[msg.sender].registered, "Not an agent");
        usdc.safeTransferFrom(msg.sender, address(this), _amount);
        agents[msg.sender].stake += _amount;
        emit AgentStakeUpdated(msg.sender, agents[msg.sender].stake);
    }

    function withdrawStake(uint256 _amount) external nonReentrant {
        Agent storage agent = agents[msg.sender];
        require(agent.registered && !agent.active, "Deactivate first");
        require(agent.stake >= _amount, "Insufficient stake");

        agent.stake -= _amount;
        usdc.safeTransfer(msg.sender, _amount);
        emit AgentStakeUpdated(msg.sender, agent.stake);
    }

    // ─── Sender Flow ──────────────────────────────────────────────────────────

    /**
     * @notice Sender locks USDC in escrow to initiate a transfer.
     * @param _grossAmount Total USDC to lock (inclusive of platform fee).
     * @param _targetCurrency ISO-4217 code of destination fiat currency.
     * @param _recipientDetails Off-chain reference (e.g. hash of bank details).
     */
    function createTransfer(
        uint256 _grossAmount,
        string calldata _targetCurrency,
        string calldata _recipientDetails
    ) external whenNotPaused nonReentrant returns (uint256 transferId) {
        require(_grossAmount > 0, "Amount must be > 0");

        uint256 fee = (_grossAmount * platformFeeBps) / BASIS_POINTS;
        uint256 netAmount = _grossAmount - fee;

        usdc.safeTransferFrom(msg.sender, address(this), _grossAmount);

        transferId = ++transferCounter;
        transfers[transferId] = Transfer({
            sender: msg.sender,
            agent: address(0),
            grossAmount: _grossAmount,
            netAmount: netAmount,
            fee: fee,
            targetCurrency: _targetCurrency,
            recipientDetails: _recipientDetails,
            createdAt: block.timestamp,
            status: TransferStatus.Pending
        });

        emit TransferCreated(transferId, msg.sender, _grossAmount, _targetCurrency);
    }

    // ─── Agent Flow ───────────────────────────────────────────────────────────

    function claimTransfer(uint256 _transferId) external whenNotPaused nonReentrant {
        Transfer storage t = transfers[_transferId];
        Agent storage agent = agents[msg.sender];

        require(t.status == TransferStatus.Pending, "Not claimable");
        require(agent.registered && agent.active, "Not an active agent");
        require(
            block.timestamp <= t.createdAt + ESCROW_TIMEOUT,
            "Transfer expired"
        );

        t.agent = msg.sender;
        t.status = TransferStatus.Claimed;

        emit TransferClaimed(_transferId, msg.sender);
    }

    /**
     * @notice Agent confirms fiat has been paid; contract releases USDC to agent.
     */
    function completeTransfer(uint256 _transferId) external nonReentrant {
        Transfer storage t = transfers[_transferId];
        require(t.agent == msg.sender, "Not assigned agent");
        require(t.status == TransferStatus.Claimed, "Not in Claimed state");

        t.status = TransferStatus.Completed;
        agents[msg.sender].totalSettled += t.netAmount;

        // Release fee to platform
        if (t.fee > 0) {
            usdc.safeTransfer(feeRecipient, t.fee);
        }
        // Release net amount to agent
        usdc.safeTransfer(msg.sender, t.netAmount);

        emit TransferCompleted(_transferId, msg.sender, t.netAmount);
    }

    // ─── Refund / Dispute ─────────────────────────────────────────────────────

    /**
     * @notice Sender can refund a Pending transfer after timeout.
     */
    function refundTransfer(uint256 _transferId) external nonReentrant {
        Transfer storage t = transfers[_transferId];
        require(t.sender == msg.sender, "Not sender");
        require(t.status == TransferStatus.Pending, "Not refundable");
        require(
            block.timestamp > t.createdAt + ESCROW_TIMEOUT,
            "Timeout not reached"
        );

        t.status = TransferStatus.Refunded;
        usdc.safeTransfer(msg.sender, t.grossAmount);

        emit TransferRefunded(_transferId, msg.sender);
    }

    /**
     * @notice Owner can force-refund or dispute a transfer.
     */
    function adminRefund(uint256 _transferId) external onlyOwner nonReentrant {
        Transfer storage t = transfers[_transferId];
        require(
            t.status == TransferStatus.Pending || t.status == TransferStatus.Claimed,
            "Cannot refund"
        );

        t.status = TransferStatus.Refunded;
        usdc.safeTransfer(t.sender, t.grossAmount);

        emit TransferRefunded(_transferId, t.sender);
    }

    function raiseDispute(uint256 _transferId) external {
        Transfer storage t = transfers[_transferId];
        require(
            msg.sender == t.sender || msg.sender == t.agent,
            "Not party to transfer"
        );
        require(t.status == TransferStatus.Claimed, "Not disputable");

        t.status = TransferStatus.Disputed;
        emit TransferDisputed(_transferId);
    }

    // ─── Admin ────────────────────────────────────────────────────────────────

    function setFee(uint256 _newFeeBps) external onlyOwner {
        require(_newFeeBps <= MAX_FEE_BPS, "Fee exceeds max");
        platformFeeBps = _newFeeBps;
        emit FeeUpdated(_newFeeBps);
    }

    function setFeeRecipient(address _newRecipient) external onlyOwner {
        require(_newRecipient != address(0), "Zero address");
        feeRecipient = _newRecipient;
        emit FeeRecipientUpdated(_newRecipient);
    }

    function pause() external onlyOwner { _pause(); }
    function unpause() external onlyOwner { _unpause(); }

    // ─── Views ────────────────────────────────────────────────────────────────

    function getTransfer(uint256 _id) external view returns (Transfer memory) {
        return transfers[_id];
    }

    function getAgent(address _agent) external view returns (Agent memory) {
        return agents[_agent];
    }

    function getActiveAgents() external view returns (address[] memory) {
        uint256 count;
        for (uint256 i = 0; i < agentList.length; i++) {
            if (agents[agentList[i]].active) count++;
        }
        address[] memory active = new address[](count);
        uint256 idx;
        for (uint256 i = 0; i < agentList.length; i++) {
            if (agents[agentList[i]].active) active[idx++] = agentList[i];
        }
        return active;
    }

    function quoteFee(uint256 _grossAmount) external view returns (uint256 fee, uint256 net) {
        fee = (_grossAmount * platformFeeBps) / BASIS_POINTS;
        net = _grossAmount - fee;
    }
}
