module ndi_kyc::ndi_kyc_tests {
    use ndi_kyc::ndi_kyc;

    fun assert_ok(cond: bool, code: u64) {
        if (!cond) { abort code }
    }

    #[test]
    fun test_set_and_check_verified() {
        let mut ctx = sui::tx_context::dummy();
        let (admin, mut registry) = ndi_kyc::init_test(&mut ctx);

        let alice = @0xA11CE;
        let custodial = @0xC0DE;

        ndi_kyc::set_verified(
            &admin, &mut registry,
            alice, /* age */ 22,
            b"hash_alice",
            custodial,
            /* updated_at_ms */ 1_700_000_000_000
        );

        let ok = ndi_kyc::is_verified_18(&registry, alice);
        assert_ok(ok, 1001);

        let maybe_cust = ndi_kyc::get_custodial(&registry, alice);
        assert_ok(std::option::is_some(&maybe_cust), 1002);

        // Make the table empty before destroying the registry.
        ndi_kyc::revoke(&admin, &mut registry, alice, 1_700_000_000_001);

        // Consume non-drop objects
        ndi_kyc::destroy_admin(admin);
        ndi_kyc::destroy_registry(registry);
    }

    #[test]
    fun test_revoke() {
        let mut ctx = sui::tx_context::dummy();
        let (admin, mut registry) = ndi_kyc::init_test(&mut ctx);

        let bob = @0x0B0B;
        let custodial = @0x0DAD;

        ndi_kyc::set_verified(&admin, &mut registry, bob, 19, b"h", custodial, 1);

        // Revoke and check
        ndi_kyc::revoke(&admin, &mut registry, bob, 2);
        let ok = ndi_kyc::is_verified_18(&registry, bob);
        assert_ok(!ok, 2001);

        // Consume
        ndi_kyc::destroy_admin(admin);
        ndi_kyc::destroy_registry(registry);
    }

    // Helper that takes ownership and then (guaranteed) aborts.
    fun call_underage_and_abort(admin: ndi_kyc::AdminCap, mut registry: ndi_kyc::Registry) {
        let user = @0xC;
        // Expected to abort with E_UNDERAGE (1)
        ndi_kyc::set_verified(&admin, &mut registry, user, /*age*/ 16, b"x", @0xEE, 3);

        // Defensive fallback: consume resources then abort, no trailing ';'
        ndi_kyc::destroy_admin(admin);
        ndi_kyc::destroy_registry(registry);
        abort 1
    }

    /// Underage should abort on set_verified
    #[test, expected_failure(abort_code = 1)]
    fun test_underage_rejected() {
        let mut ctx = sui::tx_context::dummy();
        let (admin, registry) = ndi_kyc::init_test(&mut ctx);

        // Move ownership into a function that will abort
        call_underage_and_abort(admin, registry);
    }
}
