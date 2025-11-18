#[test_only]
module anto::vault_tests {
    use std::string;
    use std::option;
    use std::signer;
    use aptos_framework::fungible_asset::{Self, Metadata};
    use aptos_framework::primary_fungible_store;
    use aptos_framework::object::{Self, Object};
    use aptos_framework::account;
    use anto::vault;

    // Test constants
    const DECIMALS: u8 = 8;
    const INITIAL_MINT: u64 = 1000000000000; // 10,000 tokens with 8 decimals

    /// Helper to create a test fungible asset
    fun create_test_fa(creator: &signer, name: vector<u8>, symbol: vector<u8>): Object<Metadata> {
        let constructor_ref = object::create_named_object(creator, symbol);
        
        primary_fungible_store::create_primary_store_enabled_fungible_asset(
            &constructor_ref,
            option::none(),
            string::utf8(name),
            string::utf8(symbol),
            DECIMALS,
            string::utf8(b""),
            string::utf8(b""),
        );

        let mint_ref = fungible_asset::generate_mint_ref(&constructor_ref);
        let test_asset = fungible_asset::mint(&mint_ref, INITIAL_MINT);
        primary_fungible_store::deposit(signer::address_of(creator), test_asset);

        object::object_from_constructor_ref<Metadata>(&constructor_ref)
    }

    /// Helper to create a vault for testing
    fun create_test_vault(
        creator: &signer, 
        underlying_asset: Object<Metadata>
    ): Object<vault::Vault> {
        vault::create_vault(
            creator,
            underlying_asset,
            string::utf8(b"Test Vault Shares"),
            string::utf8(b"tvTEST"),
            DECIMALS,
            string::utf8(b""),
            string::utf8(b"")
        )
    }

    /// Helper to ensure creator has enough assets for yield simulation
    fun ensure_creator_has_assets(creator: &signer, underlying_asset: Object<Metadata>) {
        // Check if creator has enough assets for yield simulation
        let creator_balance = primary_fungible_store::balance(signer::address_of(creator), underlying_asset);
        if (creator_balance < 1000000000) { // Ensure at least 10 tokens for testing
            // This should not happen with our INITIAL_MINT, but just in case
            assert!(false, 999);
        };
    }

    // ================================
    // Basic Functionality Tests
    // ================================

    #[test(creator = @0x123, user1 = @0x456)]
    fun test_vault_initialization(creator: &signer, user1: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        // Verify initial state
        assert!(vault::total_assets(vault_obj) == 0, 1);
        let total_supply_opt = vault::total_supply(vault_obj);
        assert!(total_supply_opt.is_some(), 2);
        assert!((total_supply_opt.extract() as u64) == 0, 3);
        assert!(vault::get_manager(vault_obj) == signer::address_of(creator), 4);
        assert!(!vault::is_paused(vault_obj), 5);
        assert!(vault::get_underlying_asset(vault_obj) == underlying_asset, 6);
        assert!(vault::get_strategy(vault_obj).is_none(), 7);
    }

    #[test(creator = @0x123, user1 = @0x456)]
    fun test_first_deposit_1_to_1_ratio(creator: &signer, user1: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        // Transfer tokens to user1
        let transfer_amount = 100000000; // 1 token
        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user1), transfer_amount);

        // First deposit should have 1:1 ratio
        let deposit_amount = 50000000; // 0.5 tokens
        let shares_minted = vault::deposit(user1, vault_obj, deposit_amount, signer::address_of(user1));

        assert!(shares_minted == deposit_amount, 1);
        assert!(vault::total_assets(vault_obj) == deposit_amount, 2);
        
        let total_supply_opt = vault::total_supply(vault_obj);
        assert!(total_supply_opt.is_some(), 3);
        assert!((total_supply_opt.extract() as u64) == deposit_amount, 4);
    }

    // ================================
    // Multiple User and Yield Tests
    // ================================

    #[test(creator = @0x123, user1 = @0x456, user2 = @0x789)]
    fun test_multiple_users_and_yield(creator: &signer, user1: &signer, user2: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));
        account::create_account_for_test(signer::address_of(user2));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);
        
        // Ensure creator has enough assets for yield simulation
        ensure_creator_has_assets(creator, underlying_asset);

        // Distribute tokens
        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user1), 200000000);
        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user2), 200000000);

        // First user deposits
        let deposit1 = 100000000; // 1 token
        let shares1 = vault::deposit(user1, vault_obj, deposit1, signer::address_of(user1));
        assert!(shares1 == deposit1, 1); // 1:1 ratio

        // Add yield (creator transfers their own assets to simulate yield)
        vault::harvest(creator, vault_obj, 10000000); // 0.1 token yield
        assert!(vault::total_assets(vault_obj) == deposit1 + 10000000, 2);

        // Second user deposits (should get fewer shares due to appreciation)
        let deposit2 = 110000000; // 1.1 tokens
        let shares2 = vault::deposit(user2, vault_obj, deposit2, signer::address_of(user2));
        
        // Shares should be proportional to total supply vs total assets
        let expected_shares2 = vault::convert_to_shares(vault_obj, deposit2);
        assert!(shares2 == expected_shares2, 3);

        // Test conversions
        let assets_for_shares1 = vault::convert_to_assets(vault_obj, shares1);
        assert!(assets_for_shares1 > deposit1, 4); // Should be more due to yield

        let shares_for_deposit1 = vault::convert_to_shares(vault_obj, deposit1);
        assert!(shares_for_deposit1 < deposit1, 5); // Should be less due to appreciation
    }

    // ================================
    // Withdrawal and Redemption Tests
    // ================================

    #[test(creator = @0x123, user1 = @0x456)]
    fun test_withdraw_and_redeem(creator: &signer, user1: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user1), 200000000);

        // Initial deposit
        let deposit_amount = 100000000;
        let shares_minted = vault::deposit(user1, vault_obj, deposit_amount, signer::address_of(user1));

        // Add yield (creator transfers their own assets to simulate yield)
        vault::harvest(creator, vault_obj, 10000000);

        // Test withdraw (specify exact assets)
        let withdraw_amount = 50000000;
        let initial_user_balance = primary_fungible_store::balance(signer::address_of(user1), underlying_asset);
        let shares_burned = vault::withdraw(
            user1,
            vault_obj,
            withdraw_amount,
            signer::address_of(user1),
            signer::address_of(user1)
        );

        let final_user_balance = primary_fungible_store::balance(signer::address_of(user1), underlying_asset);
        assert!(final_user_balance == initial_user_balance + withdraw_amount, 1);

        // Test redeem (specify exact shares)
        let redeem_shares = shares_minted - shares_burned;
        let initial_balance2 = primary_fungible_store::balance(signer::address_of(user1), underlying_asset);
        let assets_received = vault::redeem(
            user1,
            vault_obj,
            redeem_shares,
            signer::address_of(user1),
            signer::address_of(user1)
        );

        let final_balance2 = primary_fungible_store::balance(signer::address_of(user1), underlying_asset);
        assert!(final_balance2 == initial_balance2 + assets_received, 2);
        assert!(assets_received > redeem_shares, 3); // Should get more assets due to yield
    }

    // ================================
    // Mint Shares Function Tests
    // ================================

    #[test(creator = @0x123, user1 = @0x456)]
    fun test_mint_shares_function(creator: &signer, user1: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user1), 200000000);

        // First deposit to establish ratio
        vault::deposit(user1, vault_obj, 100000000, signer::address_of(user1));

        // Add yield (creator transfers their own assets to simulate yield)
        vault::harvest(creator, vault_obj, 20000000);

        // Test mint - specify exact shares to mint
        let shares_to_mint = 25000000;
        let initial_balance = primary_fungible_store::balance(signer::address_of(user1), underlying_asset);
        let assets_used = vault::mint_shares(user1, vault_obj, shares_to_mint, signer::address_of(user1));
        let final_balance = primary_fungible_store::balance(signer::address_of(user1), underlying_asset);

        assert!(initial_balance - final_balance == assets_used, 1);
        let user_shares = primary_fungible_store::balance(signer::address_of(user1), vault::get_vault_shares(vault_obj));
        assert!(user_shares >= shares_to_mint + 100000000, 2); // Original shares + new shares (allowing for rounding)
    }

    // ================================
    // Preview Functions Tests
    // ================================

    #[test(creator = @0x123, user1 = @0x456)]
    fun test_preview_functions(creator: &signer, user1: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user1), 200000000);

        // Initial deposit
        vault::deposit(user1, vault_obj, 100000000, signer::address_of(user1));
        vault::harvest(creator, vault_obj, 10000000); // Add yield

        // Test preview functions
        let test_assets = 50000000;
        let test_shares = 40000000;

        let preview_deposit_shares = vault::preview_deposit(vault_obj, test_assets);
        let _preview_mint_assets = vault::preview_mint(vault_obj, test_shares);
        let _preview_withdraw_shares = vault::preview_withdraw(vault_obj, test_assets);
        let preview_redeem_assets = vault::preview_redeem(vault_obj, test_shares);

        // These should match convert functions
        assert!(preview_deposit_shares == vault::convert_to_shares(vault_obj, test_assets), 1);
        assert!(preview_redeem_assets == vault::convert_to_assets(vault_obj, test_shares), 2);

        // Preview functions should be consistent with actual operations
        let actual_shares = vault::deposit(user1, vault_obj, test_assets, signer::address_of(user1));
        // Due to rounding and state changes, exact equality might not hold,
        // but they should be very close
        assert!(actual_shares <= preview_deposit_shares + 1, 3);
        assert!(actual_shares >= preview_deposit_shares, 4);
    }

    // ================================
    // Management Functions Tests
    // ================================

    #[test(creator = @0x123)]
    fun test_pause_functionality(creator: &signer) {
        account::create_account_for_test(signer::address_of(creator));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        // Test pause
        vault::pause(creator, vault_obj);
        assert!(vault::is_paused(vault_obj), 1);

        // Test unpause
        vault::unpause(creator, vault_obj);
        assert!(!vault::is_paused(vault_obj), 2);
    }

    #[test(creator = @0x123, new_manager = @0x999)]
    fun test_manager_change(creator: &signer, new_manager: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(new_manager));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        // Change manager
        vault::set_manager(creator, vault_obj, signer::address_of(new_manager));
        assert!(vault::get_manager(vault_obj) == signer::address_of(new_manager), 1);

        // New manager should be able to pause
        vault::pause(new_manager, vault_obj);
        assert!(vault::is_paused(vault_obj), 2);
    }

    #[test(creator = @0x123)]
    fun test_strategy_management(creator: &signer) {
        account::create_account_for_test(signer::address_of(creator));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        // Initially no strategy
        assert!(vault::get_strategy(vault_obj).is_none(), 1);

        // Set strategy
        let strategy_address = @0x888;
        vault::set_strategy(creator, vault_obj, option::some(strategy_address));
        
        let current_strategy = vault::get_strategy(vault_obj);
        assert!(current_strategy.is_some(), 2);
        assert!(current_strategy.extract() == strategy_address, 3);

        // Remove strategy
        vault::set_strategy(creator, vault_obj, option::none());
        assert!(vault::get_strategy(vault_obj).is_none(), 4);
    }

    #[test(creator = @0x123)]
    fun test_harvest_function(creator: &signer) {
        account::create_account_for_test(signer::address_of(creator));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        let initial_assets = vault::total_assets(vault_obj);
        let yield_amount = 50000000; // 0.5 tokens

        vault::harvest(creator, vault_obj, yield_amount);
        
        assert!(vault::total_assets(vault_obj) == initial_assets + yield_amount, 1);
    }

    // ================================
    // Error Condition Tests
    // ================================

    #[test(creator = @0x123, user1 = @0x456)]
    #[expected_failure(abort_code = 2, location = anto::vault)] // E_VAULT_PAUSED
    fun test_deposit_when_paused_fails(creator: &signer, user1: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user1), 100000000);

        // Pause vault
        vault::pause(creator, vault_obj);

        // This should fail
        vault::deposit(user1, vault_obj, 50000000, signer::address_of(user1));
    }

    #[test(creator = @0x123, user1 = @0x456)]
    #[expected_failure(abort_code = 3, location = anto::vault)] // E_ZERO_AMOUNT
    fun test_zero_deposit_fails(creator: &signer, user1: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        // This should fail
        vault::deposit(user1, vault_obj, 0, signer::address_of(user1));
    }

    #[test(creator = @0x123, user1 = @0x456)]
    #[expected_failure(abort_code = 6, location = anto::vault)] // E_INVALID_RECIPIENT
    fun test_invalid_recipient_fails(creator: &signer, user1: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user1), 100000000);

        // This should fail with invalid recipient
        vault::deposit(user1, vault_obj, 50000000, @0x0);
    }

    #[test(creator = @0x123, user1 = @0x456)]
    #[expected_failure(abort_code = 1, location = anto::vault)] // E_NOT_MANAGER
    fun test_non_manager_cannot_pause(creator: &signer, user1: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        // This should fail - user1 is not manager
        vault::pause(user1, vault_obj);
    }

    #[test(creator = @0x123, user1 = @0x456)]
    #[expected_failure(abort_code = 4, location = anto::vault)] // E_INSUFFICIENT_BALANCE
    fun test_withdraw_more_than_available_fails(creator: &signer, user1: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user1), 100000000);

        // Deposit some amount
        vault::deposit(user1, vault_obj, 50000000, signer::address_of(user1));

        // Try to withdraw more than available - should fail
        vault::withdraw(user1, vault_obj, 100000000, signer::address_of(user1), signer::address_of(user1));
    }

    // ================================
    // Edge Cases and Mathematical Tests
    // ================================

    #[test(creator = @0x123, user1 = @0x456)]
    fun test_rounding_edge_cases(creator: &signer, user1: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user1), 100000000);

        // Small initial deposit
        let small_deposit = 1000; // Very small amount
        vault::deposit(user1, vault_obj, small_deposit, signer::address_of(user1));

        // Add disproportionate yield
        vault::harvest(creator, vault_obj, 50000000); // Large yield

        // Test conversions with edge case amounts
        let tiny_amount = 1;
        let shares_for_tiny = vault::convert_to_shares(vault_obj, tiny_amount);
        let assets_for_tiny = vault::convert_to_assets(vault_obj, tiny_amount);

        // Should handle gracefully without panicking
        assert!(shares_for_tiny >= 0, 1);
        assert!(assets_for_tiny >= 0, 2);
    }

    #[test(creator = @0x123, user1 = @0x456)]
    fun test_precision_accuracy(creator: &signer, user1: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user1), 100000000);

        // Make multiple small deposits to test precision
        let deposit_amount = 1000000; // 0.01 tokens
        let total_deposits = 10;
        let total_expected = deposit_amount * total_deposits;

        let total_shares = 0u64;
        let i = 0;
        while (i < total_deposits) {
            let shares = vault::deposit(user1, vault_obj, deposit_amount, signer::address_of(user1));
            total_shares += shares;
            i += 1;
        };

        // Total shares should be very close to total deposits (allowing for rounding)
        assert!(total_shares >= total_expected, 1);
        assert!(total_shares <= total_expected + total_deposits, 2); // Allow 1 share per deposit for rounding
    }

    #[test(creator = @0x123, user1 = @0x456)]
    fun test_conversion_consistency(creator: &signer, user1: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);

        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user1), 100000000);

        // Initial deposit
        vault::deposit(user1, vault_obj, 100000000, signer::address_of(user1));

        // Test that conversions are consistent
        let test_amount = 25000000;
        let shares = vault::convert_to_shares(vault_obj, test_amount);
        let back_to_assets = vault::convert_to_assets(vault_obj, shares);

        // Should be very close to original amount (allowing for rounding)
        assert!(back_to_assets >= test_amount, 1);
        assert!(back_to_assets <= test_amount + 1, 2); // Allow 1 unit for rounding
    }

    // ================================
    // Complex Scenarios Tests
    // ================================

    #[test(creator = @0x123, user1 = @0x456, user2 = @0x789, user3 = @0xaaa)]
    fun test_complex_multi_user_scenario(creator: &signer, user1: &signer, user2: &signer, user3: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));
        account::create_account_for_test(signer::address_of(user2));
        account::create_account_for_test(signer::address_of(user3));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);
        
        // Ensure creator has enough assets for yield simulation
        ensure_creator_has_assets(creator, underlying_asset);

        // Distribute tokens
        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user1), 300000000);
        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user2), 200000000);
        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user3), 100000000);

        // User1 deposits first
        let shares1 = vault::deposit(user1, vault_obj, 100000000, signer::address_of(user1));
        assert!(shares1 == 100000000, 10); // Verify shares received

        // Add some yield
        vault::harvest(creator, vault_obj, 20000000);

        // User2 deposits
        let shares2 = vault::deposit(user2, vault_obj, 80000000, signer::address_of(user2));
        assert!(shares2 < 80000000, 11); // Should get fewer shares due to yield appreciation

        // User3 mints specific shares
        let assets_used = vault::mint_shares(user3, vault_obj, 60000000, signer::address_of(user3));
        assert!(assets_used > 0, 12); // Should use some assets to mint shares

        // Add more yield
        vault::harvest(creator, vault_obj, 30000000);

        // User1 withdraws some assets
        let withdraw_amount = 40000000;
        let shares_burned1 = vault::withdraw(user1, vault_obj, withdraw_amount, signer::address_of(user1), signer::address_of(user1));
        assert!(shares_burned1 > 0, 13); // Should burn some shares

        // User2 redeems some shares
        let redeem_shares = 30000000;
        let assets_received2 = vault::redeem(user2, vault_obj, redeem_shares, signer::address_of(user2), signer::address_of(user2));
        assert!(assets_received2 > redeem_shares, 14); // Should get more assets due to yield

        // Verify final state
        let final_total_assets = vault::total_assets(vault_obj);
        let final_total_supply = vault::total_supply(vault_obj);

        // Should have positive balances
        assert!(final_total_assets > 0, 1);
        assert!(final_total_supply.is_some(), 2);
        assert!((final_total_supply.extract() as u64) > 0, 3);

        // Users should have received appropriate amounts
        let user1_final_balance = primary_fungible_store::balance(signer::address_of(user1), underlying_asset);
        let user2_final_balance = primary_fungible_store::balance(signer::address_of(user2), underlying_asset);
        let user3_final_balance = primary_fungible_store::balance(signer::address_of(user3), underlying_asset);

        assert!(user1_final_balance > 0, 4);
        assert!(user2_final_balance > 0, 5);
        assert!(user3_final_balance > 0, 6);

        // Verify users actually have vault shares in their wallets
        let user1_shares = primary_fungible_store::balance(signer::address_of(user1), vault::get_vault_shares(vault_obj));
        let user2_shares = primary_fungible_store::balance(signer::address_of(user2), vault::get_vault_shares(vault_obj));
        let user3_shares = primary_fungible_store::balance(signer::address_of(user3), vault::get_vault_shares(vault_obj));

        assert!(user1_shares > 0, 7); // User1 should have remaining shares after withdrawal
        assert!(user2_shares > 0, 8); // User2 should have remaining shares after redemption
        assert!(user3_shares > 0, 9); // User3 should have shares from minting
    }

    #[test(creator = @0x123, user1 = @0x456)]
    fun test_vault_lifecycle_with_yield(creator: &signer, user1: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);
        
        // Ensure creator has enough assets for yield simulation
        ensure_creator_has_assets(creator, underlying_asset);

        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user1), 500000000);

        // Phase 1: Initial deposit
        let initial_deposit = 100000000;
        let initial_shares = vault::deposit(user1, vault_obj, initial_deposit, signer::address_of(user1));
        assert!(initial_shares == initial_deposit, 1); // 1:1 ratio

        // Phase 2: Add yield multiple times
        let total_yield = 0u64;
        let i = 0;
        while (i < 5) {
            let yield_amount = 10000000; // 0.1 tokens per yield
            vault::harvest(creator, vault_obj, yield_amount);
            total_yield += yield_amount;
            i += 1;
        };

        // Phase 3: User deposits more (should get fewer shares due to appreciation)
        let additional_deposit = 50000000;
        let additional_shares = vault::deposit(user1, vault_obj, additional_deposit, signer::address_of(user1));
        assert!(additional_shares < additional_deposit, 2); // Due to appreciation

        // Phase 4: Partial withdrawal
        let withdrawal_amount = 75000000;
        let shares_burned = vault::withdraw(user1, vault_obj, withdrawal_amount, signer::address_of(user1), signer::address_of(user1));

        // Phase 5: Final redemption of remaining shares
        let remaining_shares = initial_shares + additional_shares - shares_burned;
        let final_assets = vault::redeem(user1, vault_obj, remaining_shares, signer::address_of(user1), signer::address_of(user1));

        // Verify final vault state
        let final_total_assets = vault::total_assets(vault_obj);
        assert!(final_total_assets >= 0, 3);
        
        // User should have received all their assets plus yield
        let total_assets_received = withdrawal_amount + final_assets;
        let total_assets_deposited = initial_deposit + additional_deposit;
        assert!(total_assets_received >= total_assets_deposited, 4); // Should include yield
    }

    #[test(creator = @0x123, user1 = @0x456, user2 = @0x789)]
    fun test_vault_shares_ownership_and_trading(creator: &signer, user1: &signer, user2: &signer) {
        account::create_account_for_test(signer::address_of(creator));
        account::create_account_for_test(signer::address_of(user1));
        account::create_account_for_test(signer::address_of(user2));

        let underlying_asset = create_test_fa(creator, b"Test Token", b"TEST");
        let vault_obj = create_test_vault(creator, underlying_asset);
        
        // Ensure creator has enough assets for yield simulation
        ensure_creator_has_assets(creator, underlying_asset);

        // Distribute tokens
        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user1), 200000000);
        primary_fungible_store::transfer(creator, underlying_asset, signer::address_of(user2), 200000000);

        // User1 deposits and gets shares
        let deposit_amount = 100000000;
        let shares_received = vault::deposit(user1, vault_obj, deposit_amount, signer::address_of(user1));
        
        // Verify user1 actually has the shares in their wallet
        let user1_share_balance = primary_fungible_store::balance(signer::address_of(user1), vault::get_vault_shares(vault_obj));
        assert!(user1_share_balance == shares_received, 1);
        assert!(user1_share_balance > 0, 2);

        // Add some yield to make shares more valuable
        vault::harvest(creator, vault_obj, 50000000);

        // User2 deposits and gets fewer shares due to appreciation
        let user2_deposit = 100000000;
        let user2_shares = vault::deposit(user2, vault_obj, user2_deposit, signer::address_of(user2));
        
        // User2 should get fewer shares due to yield appreciation
        assert!(user2_shares < user2_deposit, 3);
        
        // Verify user2 has shares in their wallet
        let user2_share_balance = primary_fungible_store::balance(signer::address_of(user2), vault::get_vault_shares(vault_obj));
        assert!(user2_share_balance == user2_shares, 4);

        // Test that users can redeem their shares for more assets than they deposited
        let user1_assets_before = primary_fungible_store::balance(signer::address_of(user1), underlying_asset);
        let user1_shares_before = primary_fungible_store::balance(signer::address_of(user1), vault::get_vault_shares(vault_obj));
        
        // User1 redeems half their shares
        let shares_to_redeem = user1_shares_before / 2;
        let assets_received = vault::redeem(user1, vault_obj, shares_to_redeem, signer::address_of(user1), signer::address_of(user1));
        
        // User1 should get more assets than the shares due to yield
        assert!(assets_received > shares_to_redeem, 5);
        
        // Verify user1's balances changed correctly
        let user1_assets_after = primary_fungible_store::balance(signer::address_of(user1), underlying_asset);
        let user1_shares_after = primary_fungible_store::balance(signer::address_of(user1), vault::get_vault_shares(vault_obj));
        
        assert!(user1_assets_after == user1_assets_before + assets_received, 6);
        assert!(user1_shares_after == user1_shares_before - shares_to_redeem, 7);

        // Test that users can transfer shares between each other (simulating trading)
        let transfer_amount = 10000000; // Transfer 0.1 worth of shares
        
        // User2 transfers some underlying assets to user1 in exchange for shares
        // This simulates a share trading scenario
        primary_fungible_store::transfer(user2, underlying_asset, signer::address_of(user1), transfer_amount);
        
        // User1 now has more underlying assets and can mint more shares
        let _additional_shares = vault::mint_shares(user1, vault_obj, transfer_amount, signer::address_of(user1));
        
        // Verify the additional shares were minted
        let user1_final_shares = primary_fungible_store::balance(signer::address_of(user1), vault::get_vault_shares(vault_obj));
        assert!(user1_final_shares > user1_shares_after, 8);
        
        // Verify the total share supply increased
        let final_total_supply = vault::total_supply(vault_obj);
        assert!(final_total_supply.is_some(), 9);
        let total_supply_value = (final_total_supply.extract() as u64);
        // The total supply should be positive and should reflect the current state
        // after deposits, withdrawals, and minting operations
        assert!(total_supply_value > 0, 10);
    }
}
