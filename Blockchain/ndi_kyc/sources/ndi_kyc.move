module ndi_kyc::ndi_kyc {
    use sui::tx_context::TxContext;
    use sui::object;
    use sui::transfer;
    use sui::table::{Self as table, Table};
    use sui::event;
    use std::option;

    //
    // Types
    //

    /// One-time witness for package init.
    public struct NDI_KYC has drop {}

    /// Admin capability – holder can set / revoke KYC.
    public struct AdminCap has key, store { id: object::UID }

    /// On-chain KYC record.
    public struct KycRecord has store, drop {
        is_verified: bool,
        age: u16,
        ndi_hash: vector<u8>,
        custodial: address,
        updated_at_ms: u64,
    }

    /// Shared registry (address -> KycRecord).
    public struct Registry has key, store {
        id: object::UID,
        records: Table<address, KycRecord>,
    }

    //
    // Events
    //
    public struct KycSet has copy, drop {
        user: address,
        age: u16,
        custodial: address,
        updated_at_ms: u64
    }
    public struct KycRevoked has copy, drop {
        user: address,
        updated_at_ms: u64
    }

    //
    // Errors
    //
    const E_UNDERAGE: u64 = 1;
    const E_NOT_FOUND: u64 = 2;

    //
    // Package init (runs on publish)
    //
    fun init(_w: NDI_KYC, ctx: &mut TxContext) {
        // AdminCap to publisher
        let admin = AdminCap { id: object::new(ctx) };
        transfer::public_transfer(admin, sui::tx_context::sender(ctx));

        // Shared KYC registry
        let registry = Registry {
            id: object::new(ctx),
            records: table::new<address, KycRecord>(ctx),
        };
        transfer::share_object(registry);
    }

    //
    // Write APIs
    //

    /// Mark a user as verified (age must be >= 18). Overwrites any prior record.
    public fun set_verified(
        _admin: &AdminCap,
        registry: &mut Registry,
        user: address,
        age: u16,
        ndi_hash: vector<u8>,
        custodial: address,
        updated_at_ms: u64
    ) {
        if (age < 18) { abort E_UNDERAGE };

        if (table::contains(&registry.records, user)) {
            let _old = table::remove(&mut registry.records, user);
        };

        table::add(
            &mut registry.records,
            user,
            KycRecord {
                is_verified: true,
                age,
                ndi_hash,
                custodial,
                updated_at_ms,
            }
        );

        event::emit(KycSet { user, age, custodial, updated_at_ms });
    }

    /// Convenience for tests: verify a user as exactly 18 with default fields.
    /// (Kept `ctx` only to match test call sites; not used.)
    public fun verify_18(
        _admin: &AdminCap,
        registry: &mut Registry,
        user: address,
        _ctx: &mut TxContext
    ) {
        let age: u16 = 18;
        let ndi_hash = b"";
        let custodial = user;
        let updated_at_ms: u64 = 0;

        if (table::contains(&registry.records, user)) {
            let _old = table::remove(&mut registry.records, user);
        };
        table::add(
            &mut registry.records,
            user,
            KycRecord {
                is_verified: true,
                age,
                ndi_hash,
                custodial,
                updated_at_ms,
            }
        );
        event::emit(KycSet { user, age, custodial, updated_at_ms });
    }

    /// Revoke (delete) a user's record (requires AdminCap). No-op if absent.
    public fun revoke(
        _admin: &AdminCap,
        registry: &mut Registry,
        user: address,
        updated_at_ms: u64
    ) {
        if (table::contains(&registry.records, user)) {
            let _old = table::remove(&mut registry.records, user);
            event::emit(KycRevoked { user, updated_at_ms });
        };
    }

    //
    // Read / assert helpers
    //

    /// Assert user exists, is verified, and age >= 18; aborts on failure.
    public fun assert_verified_18(registry: &Registry, user: address) {
        if (!table::contains(&registry.records, user)) { abort E_NOT_FOUND };
        if (!(table::borrow(&registry.records, user)).is_verified) { abort E_NOT_FOUND };
        if ((table::borrow(&registry.records, user)).age < 18) { abort E_UNDERAGE };
    }

    /// Returns true iff user exists, is verified, and age >= 18.
    public fun is_verified_18(registry: &Registry, user: address): bool {
        if (!table::contains(&registry.records, user)) {
            false
        } else if (!(table::borrow(&registry.records, user)).is_verified) {
            false
        } else if ((table::borrow(&registry.records, user)).age < 18) {
            false
        } else {
            true
        }
    }

    /// Optional view: custodial address if present.
    public fun get_custodial(registry: &Registry, user: address): option::Option<address> {
        if (!table::contains(&registry.records, user)) {
            option::none<address>()
        } else {
            option::some((table::borrow(&registry.records, user)).custodial)
        }
    }

    //
    // Test-only utilities (construct & clean up)
    //

    #[test_only]
    public fun init_test(ctx: &mut TxContext): (AdminCap, Registry) {
        let admin = AdminCap { id: object::new(ctx) };
        let registry = Registry { id: object::new(ctx), records: table::new<address, KycRecord>(ctx) };
        (admin, registry)
    }

    /// Destroy the admin cap (consumes it so tests don't leak non-drop values).
    #[test_only]
    public fun destroy_admin(admin: AdminCap) {
        let AdminCap { id } = admin;
        object::delete(id);
    }

    /// Destroy the registry. This requires the table to be empty.
    /// If you verified users during the test, make sure to `revoke` them first,
    /// or skip destroying the registry.
    #[test_only]
    public fun destroy_registry(reg: Registry) {
        let Registry { id, records } = reg;
        table::destroy_empty(records);
        object::delete(id);
    }
}
