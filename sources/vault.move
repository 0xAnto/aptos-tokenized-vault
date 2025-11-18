/// Tokenized Vault Module - ERC-4626 inspired implementation for Aptos Move
/// 
/// This module implements a tokenized vault that accepts deposits of an underlying
/// fungible asset and issues vault shares representing proportional ownership.
/// Based on the ERC-4626 standard with adaptations for Aptos FA framework.
module anto::vault {
    use std::string::{String};
    use std::option::{Self, Option};
    use std::signer::address_of;
    use std::math64;
    use aptos_framework::fungible_asset::{Self, Metadata, FungibleStore, MintRef, BurnRef};
    use aptos_framework::primary_fungible_store;
    use aptos_framework::object::{Self, Object, ExtendRef};
    use aptos_framework::event;

    // Error codes
    /// Vault is not the manager
    const E_NOT_MANAGER: u64 = 1;
    /// Vault is paused
    const E_VAULT_PAUSED: u64 = 2;
    /// Zero amount
    const E_ZERO_AMOUNT: u64 = 3;
    /// Insufficient balance
    const E_INSUFFICIENT_BALANCE: u64 = 4;
    /// Insufficient allowance
    const E_INSUFFICIENT_ALLOWANCE: u64 = 5;
    /// Invalid recipient
    const E_INVALID_RECIPIENT: u64 = 6;
    /// Division by zero
    const E_DIVISION_BY_ZERO: u64 = 7;

    /// Main vault resource storing all vault state
    struct Vault has key {
        /// The underlying asset that users deposit
        underlying_asset: Object<Metadata>,
        /// Vault shares metadata object
        vault_shares: Object<Metadata>,
        /// Store for holding the underlying assets
        asset_store: Object<FungibleStore>,
        /// Extend reference for minting/burning vault shares
        extend_ref: ExtendRef,
        /// Vault manager address
        manager: address,
        /// Whether the vault is paused
        is_paused: bool,
        /// Optional strategy contract address
        strategy: Option<address>,
        /// Mint reference for vault shares
        mint_ref: MintRef,
        /// Burn reference for vault shares
        burn_ref: BurnRef,
    }

    // Events

    #[event]
    struct DepositEvent has drop, store {
        sender: address,
        owner: address,
        assets: u64,
        shares: u64,
    }

    #[event]
    struct WithdrawEvent has drop, store {
        sender: address,
        receiver: address,
        owner: address,
        assets: u64,
        shares: u64,
    }

    #[event]
    struct HarvestEvent has drop, store {
        yield_amount: u64,
    }

    #[event]
    struct PauseEvent has drop, store {
        is_paused: bool,
    }

    #[event]
    struct ManagerChangedEvent has drop, store {
        old_manager: address,
        new_manager: address,
    }

    // ======================================================================================================
    // Constructor
    // ======================================================================================================
    /// Initialize a new vault with the given underlying asset
    ///
    /// @param creator - The account creating the vault (becomes initial manager)
    /// @param underlying_asset - The fungible asset that will be deposited into vault
    /// @param vault_name - Name for the vault shares token
    /// @param vault_symbol - Symbol for the vault shares token
    /// @param vault_decimals - Decimals for vault shares (should match underlying asset)
    /// @param vault_icon - Icon URI for the vault shares token
    /// @param vault_url - URL for the vault shares token
    public fun create_vault(
        creator: &signer,
        underlying_asset: Object<Metadata>,
        vault_name: String,
        vault_symbol: String,
        vault_decimals: u8,
        vault_icon: String,
        vault_url: String,
    ): Object<Vault> {
        let creator_addr = address_of(creator);
        
        // Create the vault shares fungible asset
        let constructor_ref = object::create_named_object(creator, *vault_symbol.bytes());
        let object_signer = object::generate_signer(&constructor_ref);
        
        // Initialize vault shares as fungible asset
        primary_fungible_store::create_primary_store_enabled_fungible_asset(
            &constructor_ref,
            option::none(), // No maximum supply
            vault_name,
            vault_symbol,
            vault_decimals,
            vault_icon,
            vault_url,
        );

        let extend_ref = object::generate_extend_ref(&constructor_ref);
        let vault_shares = object::object_from_constructor_ref<Metadata>(&constructor_ref);

        // Create asset store for holding underlying assets
        let asset_store = fungible_asset::create_store(&constructor_ref, underlying_asset);

        // Create vault resource
        let vault = Vault {
            underlying_asset,
            vault_shares,
            asset_store,
            extend_ref,
            manager: creator_addr,
            is_paused: false,
            strategy: option::none(),
            mint_ref: fungible_asset::generate_mint_ref(&constructor_ref),
            burn_ref: fungible_asset::generate_burn_ref(&constructor_ref),
        };
        move_to(&object_signer, vault);

        object::object_from_constructor_ref<Vault>(&constructor_ref)
    }

    // ======================================================================================================
    // Internal Helpers
    // ======================================================================================================

    /// Internal helper to ensure vault is not paused
    inline fun ensure_not_paused(vault: &Vault) {
        assert!(!vault.is_paused, E_VAULT_PAUSED);
    }

    /// Internal helper to ensure caller is vault manager
    inline fun ensure_manager(vault: &Vault, caller: address) {
        assert!(vault.manager == caller, E_NOT_MANAGER);
    }

    /// Internal helper for ceil(a * b / c) with 128-bit intermediate arithmetic
    inline fun ceil_mul_div(a: u64, b: u64, c: u64): u64 {
        assert!(c != 0, E_DIVISION_BY_ZERO);
        let numerator = (a as u128) * (b as u128);
        let denominator = (c as u128);
        (((numerator + denominator - 1) / denominator) as u64)
    }

    /// Decimals offset for vault shares relative to underlying (ERC-4626 _decimalsOffset)
    /// Default to 0 (same decimals as underlying)
    inline fun decimals_offset(): u8 { 0 }

    /// Compute 10^exp as u64 (exp expected to be small; default offset is 0)
    inline fun pow10(exp: u8): u64 {
        let result = 1u64;
        let i = 0u8;
        while (i < exp) {
            result *= 10;
            i += 1;
        };
        result
    }

    // ======================================================================================================
    // View Functions
    // ======================================================================================================

    #[view]
    /// Returns total amount of underlying assets held by vault
    public fun total_assets(vault_obj: Object<Vault>): u64 acquires Vault {
        let vault = borrow_global<Vault>(object::object_address(&vault_obj));
        // Return live store balance to avoid drift if any
        fungible_asset::balance(vault.asset_store)
    }

    #[view]
    /// Returns total supply of vault shares
    public fun total_supply(vault_obj: Object<Vault>): Option<u128> acquires Vault {
        let vault = borrow_global<Vault>(object::object_address(&vault_obj));
        fungible_asset::supply(vault.vault_shares)
    }

    #[view]
    /// Convert underlying asset amount to equivalent shares
    public fun convert_to_shares(vault_obj: Object<Vault>, assets: u64): u64 acquires Vault {
        let vault = borrow_global<Vault>(object::object_address(&vault_obj));
        let total_supply_opt = fungible_asset::supply(vault.vault_shares);
        let total_supply = if (total_supply_opt.is_none()) { 0 } else { (total_supply_opt.extract() as u64) };
        let current_assets = fungible_asset::balance(vault.asset_store);

        // Shares = assets * (totalSupply + 10^offset) / (totalAssets + 1), floor
        let supply_augmented = total_supply + pow10(decimals_offset());
        let assets_augmented = current_assets + 1;
        math64::mul_div(assets, supply_augmented, assets_augmented)
    }

    #[view]
    /// Convert shares amount to equivalent underlying assets
    public fun convert_to_assets(vault_obj: Object<Vault>, shares: u64): u64 acquires Vault {
        let vault = borrow_global<Vault>(object::object_address(&vault_obj));
        let total_supply_opt = fungible_asset::supply(vault.vault_shares);
        let total_supply = if (total_supply_opt.is_none()) { 0 } else { (total_supply_opt.extract() as u64) };
        let current_assets = fungible_asset::balance(vault.asset_store);

        // Assets = shares * (totalAssets + 1) / (totalSupply + 10^offset), floor
        let supply_augmented = total_supply + pow10(decimals_offset());
        let assets_augmented = current_assets + 1;
        math64::mul_div(shares, assets_augmented, supply_augmented)
    }

    #[view]
    /// Preview shares that would be minted for assets deposit
    public fun preview_deposit(vault_obj: Object<Vault>, assets: u64): u64 acquires Vault {
        convert_to_shares(vault_obj, assets)
    }

    #[view]
    /// Preview assets needed to mint specific shares
    public fun preview_mint(vault_obj: Object<Vault>, shares: u64): u64 acquires Vault {
        let vault = borrow_global<Vault>(object::object_address(&vault_obj));
        let total_supply_opt = fungible_asset::supply(vault.vault_shares);
        let total_supply = if (total_supply_opt.is_none()) { 0 } else { (total_supply_opt.extract() as u64) };
        let current_assets = fungible_asset::balance(vault.asset_store);

        // Assets = ceil(shares * (totalAssets + 1) / (totalSupply + 10^offset))
        let supply_augmented = total_supply + pow10(decimals_offset());
        let assets_augmented = current_assets + 1;
        ceil_mul_div(shares, assets_augmented, supply_augmented)
    }

    #[view]
    /// Preview shares that would be burned for assets withdrawal
    public fun preview_withdraw(vault_obj: Object<Vault>, assets: u64): u64 acquires Vault {
        let vault = borrow_global<Vault>(object::object_address(&vault_obj));
        let total_supply_opt = fungible_asset::supply(vault.vault_shares);
        let total_supply = if (total_supply_opt.is_none()) { 0 } else { (total_supply_opt.extract() as u64) };
        let current_assets = fungible_asset::balance(vault.asset_store);

        // Shares = ceil(assets * (totalSupply + 10^offset) / (totalAssets + 1))
        let supply_augmented = total_supply + pow10(decimals_offset());
        let assets_augmented = current_assets + 1;
        ceil_mul_div(assets, supply_augmented, assets_augmented)
    }

    #[view]
    /// Preview assets that would be received for shares redemption
    public fun preview_redeem(vault_obj: Object<Vault>, shares: u64): u64 acquires Vault {
        convert_to_assets(vault_obj, shares)
    }

    #[view]
    /// Maximum assets that can be deposited for a given receiver (ERC-4626 maxDeposit)
    /// Since there is no per-receiver limit here, returns u64::MAX when not paused, otherwise 0
    public fun max_deposit(vault_obj: Object<Vault>, _receiver: address): u64 acquires Vault {
        let vault = borrow_global<Vault>(object::object_address(&vault_obj));
        if (vault.is_paused) { 0 } else { 18446744073709551615 }
    }

    #[view]
    /// Maximum shares that can be minted for a given receiver (ERC-4626 maxMint)
    /// Returns u64::MAX when not paused, otherwise 0
    public fun max_mint(vault_obj: Object<Vault>, _receiver: address): u64 acquires Vault {
        let vault = borrow_global<Vault>(object::object_address(&vault_obj));
        if (vault.is_paused) { 0 } else { 18446744073709551615 }
    }

    #[view]
    /// Maximum assets that can be withdrawn by owner (ERC-4626 maxWithdraw)
    /// Limited by owner's shares converted to assets and vault liquidity
    public fun max_withdraw(vault_obj: Object<Vault>, owner: address): u64 acquires Vault {
        let vault = borrow_global<Vault>(object::object_address(&vault_obj));
        if (vault.is_paused) { return 0; };
        let owner_shares = primary_fungible_store::balance(owner, vault.vault_shares);
        if (owner_shares == 0) { return 0; };
        let total_supply_opt = fungible_asset::supply(vault.vault_shares);
        if (total_supply_opt.is_none()) { return 0; };
        let total_supply = (total_supply_opt.extract() as u64);
        if (total_supply == 0) { return 0; };
        let current_assets = fungible_asset::balance(vault.asset_store);
        let owner_assets = math64::mul_div(owner_shares, current_assets, total_supply);
        if (owner_assets > current_assets) { current_assets } else { owner_assets }
    }

    #[view]
    /// Maximum shares that can be redeemed by owner (ERC-4626 maxRedeem)
    /// Limited by owner's share balance
    public fun max_redeem(vault_obj: Object<Vault>, owner: address): u64 acquires Vault {
        let vault = borrow_global<Vault>(object::object_address(&vault_obj));
        if (vault.is_paused) { return 0; };
        primary_fungible_store::balance(owner, vault.vault_shares)
    }

    #[view]
    /// Get vault manager address
    public fun get_manager(vault_obj: Object<Vault>): address acquires Vault {
        let vault = borrow_global<Vault>(object::object_address(&vault_obj));
        vault.manager
    }

    #[view]
    /// Get vault paused status
    public fun is_paused(vault_obj: Object<Vault>): bool acquires Vault {
        let vault = borrow_global<Vault>(object::object_address(&vault_obj));
        vault.is_paused
    }

    #[view]
    /// Get underlying asset metadata
    public fun get_underlying_asset(vault_obj: Object<Vault>): Object<Metadata> acquires Vault {
        let vault = borrow_global<Vault>(object::object_address(&vault_obj));
        vault.underlying_asset
    }

    #[view]
    /// Get vault shares metadata
    public fun get_vault_shares(vault_obj: Object<Vault>): Object<Metadata> acquires Vault {
        let vault = borrow_global<Vault>(object::object_address(&vault_obj));
        vault.vault_shares
    }

    #[view]
    /// Get current strategy address
    public fun get_strategy(vault_obj: Object<Vault>): Option<address> acquires Vault {
        let vault = borrow_global<Vault>(object::object_address(&vault_obj));
        vault.strategy
    }

    // ======================================================================================================
    // Core User Functions
    // ======================================================================================================

    /// Deposit assets and mint vault shares to recipient
    public fun deposit(
        depositor: &signer,
        vault_obj: Object<Vault>,
        assets: u64,
        recipient: address
    ): u64 acquires Vault {
        assert!(assets > 0, E_ZERO_AMOUNT);
        assert!(recipient != @0x0, E_INVALID_RECIPIENT);
        
        let vault_addr = object::object_address(&vault_obj);
        let vault = borrow_global_mut<Vault>(vault_addr);
        ensure_not_paused(vault);
        
        let depositor_addr = address_of(depositor);
        
        // Calculate shares to mint using ERC-4626 style formula (floor)
        let total_supply_opt = fungible_asset::supply(vault.vault_shares);
        let total_supply = if (total_supply_opt.is_none()) { 0 } else { (total_supply_opt.extract() as u64) };
        let current_assets = fungible_asset::balance(vault.asset_store);
        let supply_augmented = total_supply + pow10(decimals_offset());
        let assets_augmented = current_assets + 1;
        let shares = math64::mul_div(assets, supply_augmented, assets_augmented);
        assert!(shares > 0, E_ZERO_AMOUNT);
        
        // Transfer underlying assets from depositor to vault
        let deposit_asset = primary_fungible_store::withdraw(depositor, vault.underlying_asset, assets);
        fungible_asset::deposit(vault.asset_store, deposit_asset);
        
        // Mint vault shares to recipient
        let vault_shares = fungible_asset::mint(&vault.mint_ref, shares);
        primary_fungible_store::deposit(recipient, vault_shares);
        
        // Emit event
        event::emit(DepositEvent {
            sender: depositor_addr,
            owner: recipient,
            assets,
            shares,
        });
        
        shares
    }

    /// Mint specific amount of shares to recipient
    public fun mint_shares(
        depositor: &signer,
        vault_obj: Object<Vault>,
        shares: u64,
        recipient: address
    ): u64 acquires Vault {
        assert!(shares > 0, E_ZERO_AMOUNT);
        assert!(recipient != @0x0, E_INVALID_RECIPIENT);
        
        let vault_addr = object::object_address(&vault_obj);
        let vault = borrow_global_mut<Vault>(vault_addr);
        ensure_not_paused(vault);
        
        let depositor_addr = address_of(depositor);
        
        // Calculate assets needed using ERC-4626 style formula (ceil)
        let total_supply_opt = fungible_asset::supply(vault.vault_shares);
        let total_supply = if (total_supply_opt.is_none()) { 0 } else { (total_supply_opt.extract() as u64) };
        let current_assets = fungible_asset::balance(vault.asset_store);
        let supply_augmented = total_supply + pow10(decimals_offset());
        let assets_augmented = current_assets + 1;
        let assets = ceil_mul_div(shares, assets_augmented, supply_augmented);
        assert!(assets > 0, E_ZERO_AMOUNT);
        
        // Transfer underlying assets from depositor to vault
        let deposit_asset = primary_fungible_store::withdraw(depositor, vault.underlying_asset, assets);
        fungible_asset::deposit(vault.asset_store, deposit_asset);
        
        // Mint vault shares to recipient
        let vault_shares = fungible_asset::mint(&vault.mint_ref, shares);
        primary_fungible_store::deposit(recipient, vault_shares);
        
        // Emit event
        event::emit(DepositEvent {
            sender: depositor_addr,
            owner: recipient,
            assets,
            shares,
        });
        
        assets
    }

    /// Withdraw exact amount of assets by burning shares
    public fun withdraw(
        caller: &signer,
        vault_obj: Object<Vault>,
        assets: u64,
        recipient: address,
        owner: address
    ): u64 acquires Vault {
        assert!(assets > 0, E_ZERO_AMOUNT);
        assert!(recipient != @0x0, E_INVALID_RECIPIENT);
        
        let vault_addr = object::object_address(&vault_obj);
        let vault = borrow_global_mut<Vault>(vault_addr);
        ensure_not_paused(vault);
        
        let caller_addr = address_of(caller);
        
        // Calculate shares to burn using ERC-4626 style formula (ceil)
        let total_supply_opt = fungible_asset::supply(vault.vault_shares);
        let total_supply = if (total_supply_opt.is_none()) { 0 } else { (total_supply_opt.extract() as u64) };
        let current_assets = fungible_asset::balance(vault.asset_store);
        let supply_augmented = total_supply + pow10(decimals_offset());
        let assets_augmented = current_assets + 1;
        let shares = ceil_mul_div(assets, supply_augmented, assets_augmented);
        assert!(shares > 0, E_ZERO_AMOUNT);
        
        // Ensure sufficient assets in vault
        assert!(fungible_asset::balance(vault.asset_store) >= assets, E_INSUFFICIENT_BALANCE);
        
        // If caller is not owner, check allowance (simplified - in full implementation would check FA allowances)
        if (caller_addr != owner) {
            // In a full implementation, you'd check fungible asset allowances here
            // For now, we'll require caller to be owner
            assert!(caller_addr == owner, E_INSUFFICIENT_ALLOWANCE);
        };
        
        // Burn shares from owner
        let shares_to_burn = primary_fungible_store::withdraw(caller, vault.vault_shares, shares);
        fungible_asset::burn(&vault.burn_ref, shares_to_burn);
        
        // Transfer assets to recipient
        let withdraw_asset = fungible_asset::withdraw(&object::generate_signer_for_extending(&vault.extend_ref), vault.asset_store, assets);
        primary_fungible_store::deposit(recipient, withdraw_asset);
        
        // Emit event
        event::emit(WithdrawEvent {
            sender: caller_addr,
            receiver: recipient,
            owner,
            assets,
            shares,
        });
        shares
    }

    /// Redeem exact amount of shares for assets
    public fun redeem(
        caller: &signer,
        vault_obj: Object<Vault>,
        shares: u64,
        recipient: address,
        owner: address
    ): u64 acquires Vault {
        assert!(shares > 0, E_ZERO_AMOUNT);
        assert!(recipient != @0x0, E_INVALID_RECIPIENT);
        
        let vault_addr = object::object_address(&vault_obj);
        let vault = borrow_global_mut<Vault>(vault_addr);
        ensure_not_paused(vault);
        
        let caller_addr = address_of(caller);
        
        // Calculate assets to withdraw using ERC-4626 style formula (floor)
        let total_supply_opt = fungible_asset::supply(vault.vault_shares);
        let total_supply = if (total_supply_opt.is_none()) { 0 } else { (total_supply_opt.extract() as u64) };
        let current_assets = fungible_asset::balance(vault.asset_store);
        let supply_augmented = total_supply + pow10(decimals_offset());
        let assets_augmented = current_assets + 1;
        let assets = math64::mul_div(shares, assets_augmented, supply_augmented);
        assert!(assets > 0, E_ZERO_AMOUNT);
        
        // Ensure sufficient assets in vault
        assert!(fungible_asset::balance(vault.asset_store) >= assets, E_INSUFFICIENT_BALANCE);
        
        // If caller is not owner, check allowance
        if (caller_addr != owner) {
            assert!(caller_addr == owner, E_INSUFFICIENT_ALLOWANCE);
        };
        
        // Burn shares from owner
        let shares_to_burn = primary_fungible_store::withdraw(caller, vault.vault_shares, shares);
        fungible_asset::burn(&vault.burn_ref, shares_to_burn);
        
        // Transfer assets to recipient
        let withdraw_asset = fungible_asset::withdraw(&object::generate_signer_for_extending(&vault.extend_ref), vault.asset_store, assets);
        primary_fungible_store::deposit(recipient, withdraw_asset);
        
        // Emit event
        event::emit(WithdrawEvent {
            sender: caller_addr,
            receiver: recipient,
            owner,
            assets,
            shares,
        });
        
        assets
    }

    // ======================================================================================================
    // Manager Functions
    // ======================================================================================================  

    /// Pause the vault (only manager)
    public fun pause(manager: &signer, vault_obj: Object<Vault>) acquires Vault {
        let vault_addr = object::object_address(&vault_obj);
        let vault = borrow_global_mut<Vault>(vault_addr);
        let manager_addr = address_of(manager);
        
        ensure_manager(vault, manager_addr);
        vault.is_paused = true;
        
        event::emit(PauseEvent { is_paused: true });
    }

    /// Unpause the vault (only manager)
    public fun unpause(manager: &signer, vault_obj: Object<Vault>) acquires Vault {
        let vault_addr = object::object_address(&vault_obj);
        let vault = borrow_global_mut<Vault>(vault_addr);
        let manager_addr = address_of(manager);
        
        ensure_manager(vault, manager_addr);
        vault.is_paused = false;
        
        event::emit(PauseEvent { is_paused: false });
    }

    /// Set new vault manager (only current manager)
    public fun set_manager(current_manager: &signer, vault_obj: Object<Vault>, new_manager: address) acquires Vault {
        let vault_addr = object::object_address(&vault_obj);
        let vault = borrow_global_mut<Vault>(vault_addr);
        let current_manager_addr = address_of(current_manager);
        
        ensure_manager(vault, current_manager_addr);
        assert!(new_manager != @0x0, E_INVALID_RECIPIENT);
        
        let old_manager = vault.manager;
        vault.manager = new_manager;
        
        event::emit(ManagerChangedEvent {
            old_manager,
            new_manager,
        });
    }

    /// Set strategy contract (only manager)
    public fun set_strategy(manager: &signer, vault_obj: Object<Vault>, strategy: Option<address>) acquires Vault {
        let vault_addr = object::object_address(&vault_obj);
        let vault = borrow_global_mut<Vault>(vault_addr);
        let manager_addr = address_of(manager);
        
        ensure_manager(vault, manager_addr);
        vault.strategy = strategy;
    }

    /// Harvest yield from strategy (only manager)
    /// This is a placeholder for strategy integration
    /// TODO: Implement strategy integration
    public fun harvest(manager: &signer, vault_obj: Object<Vault>, yield_amount: u64) acquires Vault {
        let vault_addr = object::object_address(&vault_obj);
        let vault = borrow_global_mut<Vault>(vault_addr);
        let manager_addr = address_of(manager);
        
        ensure_manager(vault, manager_addr);
        
        // TODO: Implement strategy integration that transfers yield assets to the vault
        
        // Transfer underlying assets from manager to vault
        let yield_assets = primary_fungible_store::withdraw(manager, vault.underlying_asset, yield_amount);
        fungible_asset::deposit(vault.asset_store, yield_assets);
        
        event::emit(HarvestEvent { yield_amount });
    }
}
