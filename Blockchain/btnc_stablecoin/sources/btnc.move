module btnc_stablecoin::btnc {
    use sui::coin::{Self, Coin, TreasuryCap};
    use sui::tx_context::{TxContext, sender};
    use sui::transfer;
    use sui::object::{Self as object, UID};
    use sui::url;
    use std::option;

    /// One-time witness & coin type (MUST have only `drop`).
    public struct BTNC has drop {}

    /// Admin capability for mint/burn management.
    public struct AdminCap has key, store { id: UID }

    /// Package initializer (runs once on publish).
    /// Creates AdminCap, TreasuryCap<BTNC>, and CoinMetadata<BTNC>.
    fun init(w: BTNC, ctx: &mut TxContext) {
        // 1) AdminCap -> publisher
        let admin = AdminCap { id: object::new(ctx) };
        transfer::public_transfer(admin, sender(ctx));

        // 2) Create currency + metadata (icon is optional)
        let icon = option::some(url::new_unsafe_from_bytes(b"https://example.com/icons/btnc.png"));
        let (treasury, metadata) = coin::create_currency<BTNC>(
            w,
            /* decimals */ 1,
            /* symbol   */ b"BTNC",
            /* name     */ b"Bhutan Ngultrum Coin",
            /* desc     */ b"BTN-pegged stablecoin for Bhutan Bond Platform (test)",
            /* icon_url */ icon,
            ctx
        );

        // 3) Transfer both to publisher
        transfer::public_transfer(treasury, sender(ctx));
        transfer::public_transfer(metadata, sender(ctx));
    }

    /// Mint `amount` BTNC to `recipient`.
    public fun mint(
        _admin: &AdminCap,
        treasury: &mut TreasuryCap<BTNC>,
        amount: u64,
        recipient: address,
        ctx: &mut TxContext
    ) {
        let c: Coin<BTNC> = coin::mint<BTNC>(treasury, amount, ctx);
        transfer::public_transfer(c, recipient);
    }

    /// Burn a BTNC coin back into supply.
    public fun burn(
        _admin: &AdminCap,
        treasury: &mut TreasuryCap<BTNC>,
        c: Coin<BTNC>
    ) {
        coin::burn<BTNC>(treasury, c);
    }

    /// Transfer an entire coin to another user.
    public fun transfer_coin(c: Coin<BTNC>, recipient: address) {
        transfer::public_transfer(c, recipient);
    }

    /// Transfer a partial amount to another user, keeping the remainder.
    public fun transfer_amount(
        c: &mut Coin<BTNC>,
        amount: u64,
        recipient: address,
        ctx: &mut TxContext
    ) {
        let part = coin::split(c, amount, ctx);
        transfer::public_transfer(part, recipient);
    }

    /// Helper: carve out exactly `amount`, returning a new coin.
    public fun split_exact(
        c: &mut Coin<BTNC>,
        amount: u64,
        ctx: &mut TxContext
    ): Coin<BTNC> {
        coin::split(c, amount, ctx)
    }

    // -------------------------
    // Test-only faucet
    // -------------------------
        // =========================
    // Test-only helper
    // =========================
    #[test_only]
    public fun mint_for_test(amount: u64, ctx: &mut TxContext): Coin<BTNC> {
        // Create a temporary currency just for tests, then mint `amount`.
        let w = BTNC{};
        let icon = std::option::none<sui::url::Url>();
        let (mut tcap, meta) = coin::create_currency<BTNC>(
            w,
            /* decimals */ 1,
            /* symbol   */ b"BTNC",
            /* name     */ b"Bhutan Ngultrum Coin (test)",
            /* desc     */ b"Ephemeral test currency for unit tests",
            /* icon_url */ icon,
            ctx
        );
        let c: Coin<BTNC> = coin::mint<BTNC>(&mut tcap, amount, ctx);

        // Move non-drop objects off the stack to the tx sender.
        let me = sender(ctx);
        transfer::public_transfer<TreasuryCap<BTNC>>(tcap, me);
        transfer::public_transfer(meta, me);

        c
    }

}
