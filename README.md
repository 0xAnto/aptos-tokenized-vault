# Tokenized Vault on Aptos Move

A tokenized vault smart contract implementation based on the ERC-4626 standard, adapted for Aptos' Fungible Asset (FA) framework.

## Overview

This vault allows users to deposit fungible assets and receive vault shares representing proportional ownership. The design enables:

- **Proportional Ownership**: Vault shares represent your percentage of total vault assets
- **Yield Bearing**: Assets can appreciate through yield strategies (harvest function)
- **Precise Accounting**: Uses high-precision math to prevent rounding errors
- **Management Controls**: Pause/unpause functionality and manager roles
- **ERC-4626 Compatibility**: Function names and behavior match the established standard

## Architecture

### Core Components

1. **Vault Resource**: Main contract state holding assets, shares metadata, and configuration
2. **Fungible Asset Integration**: Both underlying assets and vault shares use Aptos FA standard
3. **Precise Math**: Safe arithmetic with overflow protection and proper rounding
4. **Role-Based Access**: Manager controls for administrative functions

### Key Features

#### User Functions
- `deposit(amount, recipient)` - Deposit assets, receive shares
- `mint_shares(shares, recipient)` - Specify shares to mint, pay calculated assets
- `withdraw(amount, recipient, owner)` - Withdraw exact assets, burn calculated shares
- `redeem(shares, recipient, owner)` - Redeem exact shares for calculated assets

#### View Functions  
- `total_assets()` - Total underlying assets in vault
- `total_supply()` - Total vault shares outstanding
- `convert_to_shares(assets)` - Calculate shares for given assets
- `convert_to_assets(shares)` - Calculate assets for given shares
- `preview_*()` functions - Simulate operations without executing

#### Manager Functions
- `pause()/unpause()` - Emergency controls
- `set_manager(new_manager)` - Transfer management
- `set_strategy(strategy)` - Configure yield strategy
- `harvest(yield_amount)` - Add yield to vault

## Usage Example

```move
// Example within another Move module or tests (not a CLI tx)
let vault_obj = anto::vault::create_vault(
    &deployer,
    underlying_asset_metadata,
    string::utf8(b"My Vault Shares"),
    string::utf8(b"mvSHARE"),
    8,                       // decimals
    string::utf8(b""),       // icon URI
    string::utf8(b"")        // URL
);

// Deposit assets for shares
let shares_received = anto::vault::deposit(
    &user,
    vault_obj,
    1000000000, // 10.0 tokens (8 decimals)
    user_address
);

// Later, redeem shares for assets
let assets_received = anto::vault::redeem(
    &user,
    vault_obj,
    shares_received,
    user_address,
    user_address
);
```

## Mathematical Model

### Share Price Calculation

The vault maintains a constant relationship:

```
share_price = total_assets / total_shares
```

### Conversions

```move
// Assets to shares (deposit)
shares = assets * total_supply / total_assets

// Shares to assets (redemption)  
assets = shares * total_assets / total_supply
```

### Initial Deposit

On the first deposit when no shares exist:
```move
shares = assets  // 1:1 ratio
```

### Rounding Protection

- **Mint operations**: Round up asset requirements to protect vault
- **Burn operations**: Round down asset payouts to protect vault
- **Conversions**: Use precise 64-bit arithmetic with overflow checks

## Security Features

### Access Control
- Manager-only functions protected by `ensure_manager()`
- Pause mechanism for emergency stops
- Input validation (non-zero amounts, valid addresses)

### Mathematical Safety
- Overflow protection in multiplication/division
- Division by zero checks
- Precision loss minimization

### Reentrancy Protection
- Atomic operations using Move's resource model
- State updates before external calls

## Testing

Comprehensive test suite covering:

- **Basic Operations**: Deposit, withdraw, mint, redeem
- **Edge Cases**: Zero amounts, rounding scenarios, first deposit
- **Mathematical Properties**: Conversion accuracy, share price consistency
- **Access Control**: Manager permissions, pause functionality
- **Integration**: Multi-user scenarios, yield distribution

Run tests:
```bash
aptos move test
```

## Deployment

1. **Configure Move.toml** with your addresses (`[addresses]` section)
2. **Publish the package**:
   ```bash
   aptos move publish --profile <your_profile>
   ```
3. **Interact**:
   - The module currently exposes library functions (no `entry` functions).
   - Call from another module or add `entry` wrappers to invoke via CLI.

## Function Reference

### ERC-4626 Mapping

| ERC-4626 Function | Move Implementation | Notes |
|------------------|-------------------|-------|
| `asset()` | `get_underlying_asset()` | Returns underlying asset metadata |
| `totalAssets()` | `total_assets()` | Total underlying assets |
| `totalSupply()` | `total_supply()` | Total vault shares |
| `convertToShares()` | `convert_to_shares()` | Asset→share conversion |
| `convertToAssets()` | `convert_to_assets()` | Share→asset conversion |
| `deposit()` | `deposit()` | Deposit assets for shares |
| `mint()` | `mint_shares()` | Mint specific shares |
| `withdraw()` | `withdraw()` | Withdraw specific assets |
| `redeem()` | `redeem()` | Redeem specific shares |
| `previewDeposit()` | `preview_deposit()` | Simulate deposit |
| `previewMint()` | `preview_mint()` | Simulate mint |
| `previewWithdraw()` | `preview_withdraw()` | Simulate withdraw |
| `previewRedeem()` | `preview_redeem()` | Simulate redeem |

### Additional Features

- **Pausable**: Emergency stop mechanism
- **Managed**: Role-based access control  
- **Strategy Integration**: Yield farming hooks
- **Event Emission**: Comprehensive activity logging

## Gas Optimization

- Efficient FA operations using primary stores
- Minimal storage reads/writes
- Batched operations where possible
- Optimized mathematical calculations

## Upgradability

The vault uses Aptos objects which support:
- Metadata updates
- Function additions via package upgrades
- State migration patterns

## License

MIT License

## Contributing

1. Fork the repository
2. Create feature branch
3. Add tests for new functionality  
4. Ensure all tests pass
5. Submit pull request

## Audit Considerations

Key areas for security review:
- Mathematical precision and rounding
- Access control enforcement  
- Reentrancy patterns
- Overflow/underflow protection
- Edge case handling
