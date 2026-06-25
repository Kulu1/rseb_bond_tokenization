module btnc_stablecoin::btnc_tests {
    use sui::tx_context;
    use sui::coin;

    use btnc_stablecoin::btnc;

    // Minimal assert helper
    fun assert_ok(cond: bool, code: u64) {
        if (!cond) { abort code }
    }

    // Test-only helpers
    fun mint_for_test(amount: u64, ctx: &mut tx_context::TxContext): coin::Coin<btnc::BTNC> {
        coin::mint_for_testing<btnc::BTNC>(amount, ctx)
    }
    fun burn_test_coin(c: coin::Coin<btnc::BTNC>) {
        coin::burn_for_testing<btnc::BTNC>(c);
    }

    /// Whole-coin transfer (ownership moves out; just ensure no abort).
    #[test]
    fun test_transfer_coin_whole() {
        let mut ctx = tx_context::dummy();
        let c = mint_for_test(12_345, &mut ctx); // 123.45 BTNC
        let bob = @0x0B0B;
        btnc::transfer_coin(c, bob);
    }

    /// Partial transfer: send to Carol and confirm remainder.
    #[test]
    fun test_transfer_partial_amount() {
        let mut ctx = tx_context::dummy();

        let mut c = mint_for_test(50_000, &mut ctx); // 500.00
        let carol = @0xCAFE;
        btnc::transfer_amount(&mut c, 12_000, carol, &mut ctx); // send 120.00

        let remain = coin::value<btnc::BTNC>(&c);
        assert_ok(remain == 38_000, 2001);

        burn_test_coin(c);
    }

    /// Exact split for fractional purchase amounts (cent precision).
    #[test]
    fun test_split_exact_for_fractional_purchase() {
        let mut ctx = tx_context::dummy();

        let mut wallet = mint_for_test(10_000, &mut ctx); // 100.00
        let part = btnc::split_exact(&mut wallet, 1_234, &mut ctx); // 12.34

        let p = coin::value<btnc::BTNC>(&part);
        assert_ok(p == 1_234, 3001);

        let r = coin::value<btnc::BTNC>(&wallet);
        assert_ok(r == 8_766, 3002);

        burn_test_coin(part);
        burn_test_coin(wallet);
    }

    /// Split then join back; total should be unchanged.
    #[test]
    fun test_split_then_join_roundtrip() {
        let mut ctx = tx_context::dummy();

        let mut c = mint_for_test(40_000, &mut ctx); // 400.00
        let c2 = coin::split(&mut c, 15_500, &mut ctx);
        coin::join(&mut c, c2); // mutates c, returns ()

        let v = coin::value<btnc::BTNC>(&c);
        assert_ok(v == 40_000, 4001);

        burn_test_coin(c);
    }
}
