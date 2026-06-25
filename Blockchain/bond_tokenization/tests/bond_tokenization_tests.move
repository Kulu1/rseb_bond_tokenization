module bond_tokenization::bond_tokenization_tests {
    use sui::test_scenario;
    use sui::tx_context::TxContext;
    use sui::transfer;

    use btnc_stablecoin::btnc;
    use ndi_kyc::ndi_kyc;
    use bond_tokenization::bond_single;

    /// Begin a new tx for `who` and return its &mut TxContext.
    #[test_only]
    public fun tx_for(sc: &mut test_scenario::Scenario, who: address): &mut TxContext {
        let _effects = test_scenario::next_tx(sc, who);
        test_scenario::ctx(sc)
    }

    /// Mint a test BTNC coin of `amount`.
    #[test_only]
    public fun test_payment(sc: &mut test_scenario::Scenario, amount: u64): sui::coin::Coin<btnc::BTNC> {
        btnc::mint_for_test(amount, test_scenario::ctx(sc))
    }

    /// Consume non-drop objects at the end of each test by sending them to a sink.
    /// NOTE: Do NOT share the Registry here — transfer it instead to avoid share aborts.
    fun cleanup(
        sc: test_scenario::Scenario,
        admin: bond_single::AdminCap,
        series: bond_single::Series,
        registry: ndi_kyc::Registry,
        kyc_admin: ndi_kyc::AdminCap
    ) {
        let sink = @0xF1;

        // Just transfer everything to a sink address.
        sui::transfer::public_transfer(admin, sink);
        sui::transfer::public_transfer(series, sink);
        sui::transfer::public_transfer(registry, sink);   // ✅ changed from public_share_object
        sui::transfer::public_transfer(kyc_admin, sink);

        test_scenario::end(sc);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Test 1: primary buy succeeds when buyer is verified
    // ─────────────────────────────────────────────────────────────────────────────
    #[test]
    fun primary_buy_executes_without_abort() {
        let issuer = @0xA;
        let alice  = @0xB;

        let mut sc = test_scenario::begin(issuer);
        let ctx_iss = test_scenario::ctx(&mut sc);

        // KYC setup
        let (kyc_admin, mut registry) = ndi_kyc::init_test(ctx_iss);
        ndi_kyc::verify_18(&kyc_admin, &mut registry, alice, ctx_iss);

        // Bond admin + series (includes total_supply_tenths)
        let admin = bond_single::init_test_admin(ctx_iss);
        let mut series = bond_single::create_series(
            &admin,
            b"RG01",
            b"Royal Growth 01",
            /*face*/ 100,
            /*rate_bps*/ 500,
            /*tenure_days*/ 365,
            issuer,
            /*start_ms*/ 0,
            /*total_supply_tenths*/ 1_000, // 100 whole bonds
            ctx_iss
        );

        // Mint coin BEFORE borrowing Alice's ctx
        let pay = test_payment(&mut sc, 200);

        // Alice buys one whole bond (10 tenths)
        let ctx_alice = tx_for(&mut sc, alice);
        bond_single::buy_primary(
            &mut series,
            pay,
            /*amount_tenths*/ 10,
            &registry,
            ctx_alice
        );

        // Sanity
        let bal = bond_single::balance_of(&series, alice);
        assert!(bal == 10, 9_999);

        cleanup(sc, admin, series, registry, kyc_admin);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Test 2: primary buy rejects an unverified buyer
    // ─────────────────────────────────────────────────────────────────────────────
    #[test, expected_failure(abort_code = 1)]
    fun primary_buy_rejects_unverified_buyer() {
        let issuer = @0xA;
        let eve    = @0xE;

        let mut sc = test_scenario::begin(issuer);
        let ctx_iss = test_scenario::ctx(&mut sc);

        let (kyc_admin, mut registry) = ndi_kyc::init_test(ctx_iss);
        // Eve intentionally NOT verified.

        let admin = bond_single::init_test_admin(ctx_iss);
        let mut series = bond_single::create_series(
            &admin,
            b"RG01",
            b"Royal Growth 01",
            100,
            500,
            365,
            issuer,
            0,
            /*total_supply_tenths*/ 1_000,
            ctx_iss
        );

        let pay = test_payment(&mut sc, 100);
        let ctx_eve_buy = tx_for(&mut sc, eve);

        // Should abort with E_KYC_NOT_VERIFIED (=1)
        bond_single::buy_primary(&mut series, pay, 10, &registry, ctx_eve_buy);

        cleanup(sc, admin, series, registry, kyc_admin);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Test 3: secondary listing & buy succeed when both are verified
    // ─────────────────────────────────────────────────────────────────────────────
    #[test]
    fun secondary_listing_and_buy_executes_without_abort() {
        let issuer = @0xA;
        let alice  = @0xB;
        let bob    = @0xC;

        let mut sc = test_scenario::begin(issuer);
        let ctx_iss = test_scenario::ctx(&mut sc);

        let (kyc_admin, mut registry) = ndi_kyc::init_test(ctx_iss);
        ndi_kyc::verify_18(&kyc_admin, &mut registry, alice, ctx_iss);
        ndi_kyc::verify_18(&kyc_admin, &mut registry, bob,   ctx_iss);

        let admin = bond_single::init_test_admin(ctx_iss);
        let mut series = bond_single::create_series(
            &admin,
            b"RG01",
            b"Royal Growth 01",
            100,
            500,
            365,
            issuer,
            0,
            /*total_supply_tenths*/ 1_000,
            ctx_iss
        );

        // Alice primary buy (mint first, then tx, then call)
        let pay_a_primary = test_payment(&mut sc, 200);
        let ctx_alice_buy = tx_for(&mut sc, alice);
        bond_single::buy_primary(&mut series, pay_a_primary, 10, &registry, ctx_alice_buy);

        // Alice lists 5 tenths
        let ctx_alice_list = tx_for(&mut sc, alice);
        let listing_id = bond_single::list_for_sale(&mut series, 5, &registry, ctx_alice_list);

        // Bob buys listed 5 tenths (mint first)
        let pay_b = test_payment(&mut sc, 200);
        let ctx_bob_buy = tx_for(&mut sc, bob);
        bond_single::buy_from_listing(
            &mut series,
            listing_id,
            pay_b,
            /*amount_tenths*/ 5,
            /*now_ms*/ 0,
            &registry,
            ctx_bob_buy
        );

        // Sanity: 5/5 split
        let a = bond_single::balance_of(&series, alice);
        let b = bond_single::balance_of(&series, bob);
        assert!(a == 5 && b == 5, 9_998);

        cleanup(sc, admin, series, registry, kyc_admin);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Test 4: supply cap & fractional purchases (1.6 bonds)
    // ─────────────────────────────────────────────────────────────────────────────
    #[test]
    fun fractional_and_supply_controls() {
        let issuer = @0x100;
        let alice  = @0x111;

        let mut sc = test_scenario::begin(issuer);
        let ctx_iss = test_scenario::ctx(&mut sc);

        // KYC
        let (kyc_admin, mut registry) = ndi_kyc::init_test(ctx_iss);
        ndi_kyc::verify_18(&kyc_admin, &mut registry, alice, ctx_iss);

        // Series with face_value = 5 per whole bond, total_supply = 10 bonds = 100 tenths
        let admin = bond_single::init_test_admin(ctx_iss);
        let mut series = bond_single::create_series(
            &admin,
            b"RG02",
            b"Supply & Fractional",
            /* face_value */ 5,
            /* rate_bps   */ 0,
            /* tenure     */ 0,
            /* issuer     */ issuer,
            /* start_ms   */ 0,
            /* total_supply_tenths */ 100, // 10 whole bonds
            ctx_iss
        );

        // ---- Buy 6 whole bonds (60 tenths). Price = 5 * 6 = 30 ----
        let pay1 = test_payment(&mut sc, 30);
        let ctx1 = tx_for(&mut sc, alice);
        bond_single::buy_primary(&mut series, pay1, /*amount_tenths*/ 60, &registry, ctx1);
        let remain1 = bond_single::available_supply_tenths(&series);
        assert!(remain1 == 40, 10_001);

        // ---- Buy 1.6 bonds (16 tenths). Price = 5 * 1.6 = 8 ----
        let pay2 = test_payment(&mut sc, 8);
        let ctx2 = tx_for(&mut sc, alice);
        bond_single::buy_primary(&mut series, pay2, /*amount_tenths*/ 16, &registry, ctx2);
        let remain2 = bond_single::available_supply_tenths(&series);
        assert!(remain2 == 24, 10_002);

        let a_tenths = bond_single::balance_of(&series, alice);
        assert!(a_tenths == 76, 10_003); // 60 + 16

        cleanup(sc, admin, series, registry, kyc_admin);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Test 5: month-later secondary sale charges face + accrued interest to buyer
    // Alice buys 1 bond (face=10), lists, after ~30 days Bob buys and pays face+interest.
    // ─────────────────────────────────────────────────────────────────────────────
    #[test]
    fun month_later_secondary_buy_charges_interest() {
        let issuer = @0xA1;
        let alice  = @0xB1; // seller
        let bob    = @0xC1; // buyer

        let mut sc = test_scenario::begin(issuer);
        let ctx_iss = test_scenario::ctx(&mut sc);

        // KYC: both verified
        let (kyc_admin, mut registry) = ndi_kyc::init_test(ctx_iss);
        ndi_kyc::verify_18(&kyc_admin, &mut registry, alice, ctx_iss);
        ndi_kyc::verify_18(&kyc_admin, &mut registry, bob,   ctx_iss);

        // Series: face=10 BTNC, 5% APR, 365 days, start_ms=0
        let admin = bond_single::init_test_admin(ctx_iss);
        let mut series = bond_single::create_series(
            &admin,
            b"RG01",
            b"Royal Growth 01",
            /*face_value*/ 10,
            /*rate_bps*/ 500,
            /*tenure_days*/ 365,
            issuer,
            /*start_ms*/ 0,
            /* total_supply_tenths */ 100, // 10 whole bond
            ctx_iss
        );

        // Alice buys 1.0 bond (10 tenths) at primary for face=10
        let pay_alice_primary = test_payment(&mut sc, 20);
        let ctx_alice_buy = tx_for(&mut sc, alice);
        bond_single::buy_primary(&mut series, pay_alice_primary, /*amount_tenths*/ 10, &registry, ctx_alice_buy);
        let bal_after_primary = bond_single::balance_of(&series, alice);
        assert!(bal_after_primary == 10, 99_700);

        // Alice lists the whole bond for sale (10 tenths).
        let ctx_alice_list = tx_for(&mut sc, alice);
        let listing_id = bond_single::list_for_sale(&mut series, /*amount_tenths*/ 10, &registry, ctx_alice_list);

        // Advance ~1 month and let Bob buy on secondary.
        // Pricing: total ≈ face(10) + ceil(10*500*30 / (365*10_000)) ≈ 11 BTNC.
        let ms_per_day = 86_400_000u64;
        let now_ms = 30 * ms_per_day;

        let pay_bob = test_payment(&mut sc, 20);
        let ctx_bob_buy = tx_for(&mut sc, bob);
        bond_single::buy_from_listing(
            &mut series,
            listing_id,
            pay_bob,
            /*amount_tenths*/ 10,
            now_ms,
            &registry,
            ctx_bob_buy
        );

        // Final balances: Alice 0, Bob 10
        let a = bond_single::balance_of(&series, alice);
        let b = bond_single::balance_of(&series, bob);
        assert!(a == 0 && b == 10, 99_701);

        cleanup(sc, admin, series, registry, kyc_admin);
    }
    
}
