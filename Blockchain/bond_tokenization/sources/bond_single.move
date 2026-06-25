module bond_tokenization::bond_single {
    use sui::object::UID;
    use sui::tx_context::{TxContext, sender};
    use sui::transfer;
    use sui::event;
    use sui::table::{Self as table, Table};
    use sui::coin::{Self as coin, Coin};

    use btnc_stablecoin::btnc;
    use ndi_kyc::ndi_kyc;

    // -------- Errors --------
    const E_KYC_NOT_VERIFIED: u64 = 1;
    const E_ZERO_AMOUNT: u64 = 2;
    const E_HOLDINGS_INSUFFICIENT: u64 = 3;
    const E_NOT_FOUND: u64 = 4;
    const E_PRICE: u64 = 5;
    const E_SUPPLY: u64 = 6; // NEW: not enough remaining supply

    // -------- Admin capability --------
    public struct AdminCap has key, store { id: UID }

    // -------- Secondary listing --------
    public struct Listing has store, drop {
        seller: address,
        amount_tenths: u64,
        created_ms: u64,
    }

    // -------- Series (single-value growth bond; 1 bond == 10 tenths) --------
    public struct Series has key, store {
        id: UID,
        symbol: vector<u8>,
        name: vector<u8>,
        face_value: u64,           // in BTNC base units - per WHOLE bond
        rate_bps: u64,             // 500 = 5% APR
        tenure_days: u64,
        start_ms: u64,             // issuance start
        issuer: address,           // receives primary proceeds

        // NEW: total supply cap and sold tracking (in tenths)
        total_supply_tenths: u64,  // hard cap, e.g. 10 bonds => 100 tenths
        sold_tenths: u64,          // primary-only issued amount so far

        holdings: Table<address, u64>,  // address -> tenths
        listings: Table<u64, Listing>,  // listingId -> listing
        next_listing_id: u64,
    }

    // -------- Events --------
    public struct PrimaryBought has copy, drop {
        buyer: address,
        amount_tenths: u64,
        paid: u64,
    }

    public struct SecondaryListed has copy, drop {
        seller: address,
        amount_tenths: u64,
        listing_id: u64,
    }

    public struct SecondaryBought has copy, drop {
        buyer: address,
        seller: address,
        amount_tenths: u64,
        paid: u64,
        listing_id: u64,
    }

    // ========================= Test helper =========================
    #[test_only]
    public fun init_test_admin(ctx: &mut TxContext): AdminCap {
        AdminCap { id: sui::object::new(ctx) }
    }

    // ============================ Views =============================
    public fun balance_of(series: &Series, owner: address): u64 {
        if (table::contains(&series.holdings, owner)) {
            *table::borrow(&series.holdings, owner)
        } else {
            0
        }
    }

    public fun listing_amount(series: &Series, listing_id: u64): u64 {
        if (table::contains(&series.listings, listing_id)) {
            let lr = table::borrow(&series.listings, listing_id);
            lr.amount_tenths
        } else {
            0
        }
    }

    // NEW: supply views
    public fun available_supply_tenths(series: &Series): u64 {
        series.total_supply_tenths - series.sold_tenths
    }
    public fun total_supply_bonds(series: &Series): u64 {
        series.total_supply_tenths / 10
    }
    public fun sold_bonds(series: &Series): u64 {
        series.sold_tenths / 10
    }
    public fun balance_bonds(series: &Series, owner: address): u64 {
        balance_of(series, owner) / 10
    }

    // NEW: simplified accrued interest view for an address (uses series.start_ms)
    public fun view_accrued_interest(series: &Series, owner: address, now_ms: u64): u64 {
        let tenths = balance_of(series, owner);
        if (tenths == 0) { return 0 };
        let face = primary_price(series, tenths);
        let ms_per_day = 86_400_000u64;
        let days = if (now_ms > series.start_ms) { (now_ms - series.start_ms) / ms_per_day } else { 0 };
        let num: u128 = (face as u128) * (series.rate_bps as u128) * (days as u128);
        let denom: u128 = 10_000u128 * 365u128;
        ((num + denom - 1) / denom) as u64
    }

    // ===================== Series lifecycle =========================
    public fun create_series(
        _admin: &AdminCap,
        symbol: vector<u8>,
        name: vector<u8>,
        face_value: u64,
        rate_bps: u64,
        tenure_days: u64,
        issuer: address,
        start_ms: u64,

        // NEW: cap argument (in tenths) e.g. for 10 bonds pass 100
        total_supply_tenths: u64,

        ctx: &mut TxContext
    ): Series {
        Series {
            id: sui::object::new(ctx),
            symbol,
            name,
            face_value,
            rate_bps,
            tenure_days,
            start_ms,
            issuer,
            total_supply_tenths,
            sold_tenths: 0,
            holdings: table::new<address, u64>(ctx),
            listings: table::new<u64, Listing>(ctx),
            next_listing_id: 1,
        }
    }

    // ========================= Primary buy ==========================
    /// Primary: pay face_value * (amount_tenths / 10). KYC 18+ required.
    /// Enforces supply cap.
    public fun buy_primary(
        series: &mut Series,
        mut payment: Coin<btnc::BTNC>,
        amount_tenths: u64,
        registry: &ndi_kyc::Registry,
        ctx: &mut TxContext
    ) {
        let who = sender(ctx);
        assert!(ndi_kyc::is_verified_18(registry, who), E_KYC_NOT_VERIFIED);
        assert!(amount_tenths > 0, E_ZERO_AMOUNT);

        // NEW: enforce supply cap
        let remain = available_supply_tenths(series);
        assert!(amount_tenths <= remain, E_SUPPLY);

        let price = primary_price(series, amount_tenths);
        let pay_val = coin::value<btnc::BTNC>(&payment);
        assert!(pay_val >= price, E_PRICE);

        // Return change if any
        if (pay_val > price) {
            let change = coin::split<btnc::BTNC>(&mut payment, pay_val - price, ctx);
            transfer::public_transfer(change, who);
        };

        // Send priced portion (if zero, return the whole coin to buyer)
        if (price == 0) {
            transfer::public_transfer(payment, who);
        } else {
            transfer::public_transfer(payment, series.issuer);
        };

        // Credit holdings and update sold counter
        add_holding(series, who, amount_tenths);
        series.sold_tenths = series.sold_tenths + amount_tenths;

        event::emit(PrimaryBought { buyer: who, amount_tenths, paid: price });
    }

    // ====================== Secondary market ========================
    public fun list_for_sale(
        series: &mut Series,
        amount_tenths: u64,
        registry: &ndi_kyc::Registry,
        ctx: &mut TxContext
    ): u64 {
        let who = sender(ctx);
        assert!(ndi_kyc::is_verified_18(registry, who), E_KYC_NOT_VERIFIED);
        assert!(amount_tenths > 0, E_ZERO_AMOUNT);

        sub_holding(series, who, amount_tenths);

        let id = series.next_listing_id;
        series.next_listing_id = id + 1;
        let listing = Listing { seller: who, amount_tenths, created_ms: series.start_ms };
        table::add(&mut series.listings, id, listing);

        event::emit(SecondaryListed { seller: who, amount_tenths, listing_id: id });
        id
    }

    public fun buy_from_listing(
        series: &mut Series,
        listing_id: u64,
        mut payment: Coin<btnc::BTNC>,
        amount_tenths: u64,
        now_ms: u64,
        registry: &ndi_kyc::Registry,
        ctx: &mut TxContext
    ) {
        let buyer = sender(ctx);
        assert!(ndi_kyc::is_verified_18(registry, buyer), E_KYC_NOT_VERIFIED);
        assert!(amount_tenths > 0, E_ZERO_AMOUNT);
        assert!(table::contains(&series.listings, listing_id), E_NOT_FOUND);

        // immutable borrow first
        let lr = table::borrow(&series.listings, listing_id);
        let seller = lr.seller;
        let listed_avail = lr.amount_tenths;
        assert!(amount_tenths <= listed_avail, E_HOLDINGS_INSUFFICIENT);

        let price = secondary_price(series, amount_tenths, now_ms);
        let pay_val = coin::value<btnc::BTNC>(&payment);
        assert!(pay_val >= price, E_PRICE);

        if (pay_val > price) {
            let change = coin::split<btnc::BTNC>(&mut payment, pay_val - price, ctx);
            transfer::public_transfer(change, buyer);
        };

        if (price == 0) {
            transfer::public_transfer(payment, buyer);
        } else {
            transfer::public_transfer(payment, seller);
        };

        // mutate listing
        let lm = table::borrow_mut(&mut series.listings, listing_id);
        lm.amount_tenths = listed_avail - amount_tenths;
        if (listed_avail == amount_tenths) {
            let _ = table::remove(&mut series.listings, listing_id);
        };

        add_holding(series, buyer, amount_tenths);

        event::emit(SecondaryBought { buyer, seller, amount_tenths, paid: price, listing_id });
    }

    // =========================== Pricing ============================
    /// Primary price: face_value * tenths / 10
    fun primary_price(series: &Series, amount_tenths: u64): u64 {
        (series.face_value * amount_tenths) / 10
    }

    /// Secondary price = face + accrued interest from start_ms to now_ms
    /// interest = face * rate_bps * days / (365 * 10_000)
    fun secondary_price(series: &Series, amount_tenths: u64, now_ms: u64): u64 {
        let face = primary_price(series, amount_tenths);
        if (face == 0) { return 0 };

        let ms_per_day = 86_400_000u64;
        let days =
            if (now_ms > series.start_ms) { (now_ms - series.start_ms) / ms_per_day } else { 0 };

        let num: u128 = (face as u128) * (series.rate_bps as u128) * (days as u128);
        let denom: u128 = 10_000u128 * 365u128;
        let interest: u64 = ((num + denom - 1) / denom) as u64; // ceil divide
        face + interest
    }

    // ======================== Holding helpers =======================
    fun add_holding(series: &mut Series, owner: address, delta_tenths: u64) {
        if (table::contains(&series.holdings, owner)) {
            let r = table::borrow_mut(&mut series.holdings, owner);
            *r = *r + delta_tenths;
        } else {
            table::add(&mut series.holdings, owner, delta_tenths);
        }
    }

    fun sub_holding(series: &mut Series, owner: address, delta_tenths: u64) {
        let have = balance_of(series, owner);
        assert!(have >= delta_tenths, E_HOLDINGS_INSUFFICIENT);
        let newv = have - delta_tenths;
        if (newv == 0) {
            if (table::contains(&series.holdings, owner)) {
                let _ = table::remove(&mut series.holdings, owner);
            }
        } else {
            if (table::contains(&series.holdings, owner)) {
                let r = table::borrow_mut(&mut series.holdings, owner);
                *r = newv;
            } else {
                table::add(&mut series.holdings, owner, newv);
            }
        }
    }

    // ======================== Destruction (tests) ===================
    #[test_only]
    public fun destroy_admin(admin: AdminCap) {
        let AdminCap { id } = admin;
        sui::object::delete(id);
    }

    #[test_only]
    public fun destroy_series(series: Series) {
        let Series {
            id,
            symbol: _,
            name: _,
            face_value: _,
            rate_bps: _,
            tenure_days: _,
            issuer: _,
            start_ms: _,
            total_supply_tenths: _,
            sold_tenths: _,
            next_listing_id: _,
            holdings,
            listings
        } = series;

        sui::table::destroy_empty(holdings);
        sui::table::destroy_empty(listings);
        sui::object::delete(id);
    }
}
