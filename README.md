# SwiftRemit — Smart Contracts

Solidity contracts for the SwiftRemit escrow remittance system, built with Hardhat.

## Contracts

### `SwiftRemit.sol`
The core escrow contract. Key responsibilities:

- **Agent registration** — owner registers agents with a USDC stake as collateral
- **Transfer lifecycle** — `createTransfer` → `claimTransfer` → `completeTransfer`
- **Refunds** — sender can reclaim funds after the 24-hour escrow timeout
- **Disputes** — either party can raise a dispute; admin can force-refund
- **Fee collection** — configurable platform fee (max 5%) sent to a fee recipient on settlement

### `MockUSDC.sol`
A minimal ERC-20 token with 6 decimals for local development and testing only.

## Transfer States

```
Pending → Claimed → Completed
                 ↘ Disputed
       ↘ Refunded (timeout)
```

## Setup

```bash
npm install
```

Copy the root `.env.example` to `.env` and fill in the required values.

## Commands

```bash
# Compile contracts
npm run compile

# Run tests
npm run test

# Start a local Hardhat node
npm run node

# Deploy locally (requires node running)
npm run deploy:local

# Deploy to Sepolia testnet
npm run deploy:testnet

# Generate TypeChain types
npm run typechain
```

## Environment Variables

| Variable | Description |
|---|---|
| `DEPLOYER_PRIVATE_KEY` | Wallet private key used for deployment |
| `SEPOLIA_RPC_URL` | RPC endpoint for Sepolia |
| `POLYGON_AMOY_RPC_URL` | RPC endpoint for Polygon Amoy |
| `USDC_ADDRESS` | USDC contract address on the target network |
| `FEE_RECIPIENT` | Address that receives the platform fee |
| `ETHERSCAN_API_KEY` | For contract verification on Etherscan |
| `POLYGONSCAN_API_KEY` | For contract verification on Polygonscan |

## Testnet USDC Addresses

| Network | Address |
|---|---|
| Sepolia | `0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238` |
| Polygon Amoy | Check Circle's developer docs |

## Contract Architecture

```
SwiftRemit
├── Ownable          (OpenZeppelin)
├── ReentrancyGuard  (OpenZeppelin)
├── Pausable         (OpenZeppelin)
└── SafeERC20        (OpenZeppelin)
```
