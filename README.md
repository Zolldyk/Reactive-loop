# Reactive Leverage Loop

A decentralized DeFi leverage automation system built on the Reactive Network that enables automated looped leverage positions on Aave V3 with Uniswap V2 integration for collateral swaps.

## Overview

Reactive Leverage Loop is a three-contract system that automates the process of creating leveraged positions on Aave V3 by:
1. **LeverageLoopOrigin** (Sepolia): User-facing contract for initiating leverage loops
2. **LeverageLoopReactive** (Reactive Network): Event orchestrator that monitors Origin contract events
3. **LeverageLoopExecutor** (Sepolia): Execution contract that performs Aave deposits, borrows, and Uniswap swaps

The system leverages the Reactive Network's cross-chain event subscription capabilities to automatically execute multi-step DeFi operations without requiring active user intervention.

## Architecture

### Three-Contract System

- **Origin Contract** (Ethereum Sepolia): Entry point for users to request leverage loops
- **Reactive Contract** (Reactive Network Lasna): Listens for events from Origin and triggers Executor
- **Executor Contract** (Ethereum Sepolia): Executes the actual DeFi operations (Aave deposits/borrows, Uniswap swaps)

### Key Features

- Automated looped leverage on Aave V3
- Collateral swapping via Uniswap V2
- Health factor monitoring and validation
- Reactive Network event-driven execution
- Non-custodial (users maintain ownership of positions)

## Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation) (v0.2.0+)
- Git

## Setup

### 1. Clone the Repository

```bash
git clone <repository-url>
cd reactive-loop
```

### 2. Install Dependencies

```bash
forge install
```

This will install:
- OpenZeppelin Contracts v5.0+
- Aave V3 Core interfaces
- Uniswap V2 Periphery interfaces
- Reactive Network SDK (reactive-lib)
- Forge Standard Library

### 3. Configure Environment Variables

Copy the example environment file and configure with your values:

```bash
cp .env.example .env
```

Edit `.env` and add:
- `SEPOLIA_RPC_URL`: Your Sepolia RPC endpoint (Alchemy or Infura)
- `REACTIVE_RPC_URL`: Reactive Network Lasna testnet RPC endpoint
- `PRIVATE_KEY`: Your deployer wallet private key (testnet only)
- `ETHERSCAN_API_KEY`: Your Etherscan API key for contract verification

### 4. Build

```bash
forge build
```

### 5. Run Tests

```bash
forge test
```

## Development

### Project Structure

```
reactive-loop/
├── src/                    # Smart contract source
│   ├── LeverageLoopOrigin.sol
│   ├── LeverageLoopReactive.sol
│   ├── LeverageLoopExecutor.sol
│   ├── interfaces/
│   ├── libraries/
│   └── types/
├── test/                   # Test suite
│   ├── unit/
│   ├── integration/
│   └── mocks/
├── script/                 # Deployment scripts
├── lib/                    # Dependencies (git submodules)
├── docs/                   # Documentation
└── foundry.toml           # Foundry configuration
```

### Formatting

Format code using Foundry's formatter:

```bash
forge fmt
```

### Gas Profiling

Generate gas snapshots:

```bash
forge snapshot
```

## Blockchain Networks

### Testnet Deployment

- **Ethereum Sepolia** (Chain ID: 11155111)
  - Origin and Executor contracts
  - Aave V3 Protocol integration
  - Uniswap V2 Protocol integration

- **Reactive Network Lasna** (Chain ID: 5318007)
  - Reactive orchestrator contract

## Resources

- [Reactive Network Documentation](https://reactive.network/docs)
- [Aave V3 Documentation](https://docs.aave.com/developers)
- [Uniswap V2 Documentation](https://docs.uniswap.org/contracts/v2/overview)
- [Foundry Book](https://book.getfoundry.sh/)

## License

MIT
