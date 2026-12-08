# Soundly Pro: Financial, Billing & GCP Architecture Analysis

This document covers the complete financial, operational, and backend engineering design for **Soundly Pro** on **Apple StoreKit 2 + Google Cloud Platform (Firebase / Cloud Functions `us-west1` / Firestore / BigQuery)**—including pricing unit economics, declined payments, refunds, fraud defense, multi-account edge cases, and VIP / discounted download links.

---

## 1. Pricing Psychology, Commission & GCP Unit Economics

### 1.1 Recommended Pricing, Free Trials & Tier Anchoring

Pairing a high-conversion **$9.99/yr** commuter rate (with a **1-Month Free** baseline trial + **3–6 Month Free** Seattle Launch Offer Codes) against an impulse-friendly **$0.99/mo** tier and a **$39.99** Lifetime anchor maximizes adoption, habit formation, and recurring Annual ARR:

| Tier | Product ID | Retail Price | Net Proceeds (15% Apple SBP*) | Net Proceeds (30% Standard) | Strategic Role |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Soundly Pro: Explorer (Monthly)** | `net.rozar.soundly.pro.monthly` | **$0.99 / mo** | **$0.84 / mo** | $0.69 / mo | Under-$1 impulse entry tier ($11.88/yr; no baseline trial). Catches visitors and casual riders. |
| **Soundly Pro: Commuter (Annual)** | `net.rozar.soundly.pro.annual` | **$9.99 / yr** | **$8.49 / yr** | $6.99 / yr | **Primary conversion target ("2 Months Free" + 1-Month Free baseline trial; 3–6 Mo Free Seattle Launch Offer Code).** Works out to **$0.83/mo**—less than a third of a single $3.00 Link fare per month. |
| **Soundly Pro: Emerald (Lifetime)** | `net.rozar.soundly.pro.emerald` | **$39.99 once** | **$33.99** | $27.99 | **4.0x Annual anchor.** Makes $9.99/yr look like an instant bargain while capturing ~4 years of LTV upfront from die-hard supporters. |

*\*Enroll in the **Apple App Store Small Business Program** before your first sale. Any developer earning under $1M USD/year in net App Store proceeds qualifies for a **15% commission** instead of 30% from Day 1 (including Non-Consumable Lifetime unlocks and Year-1 subscriptions).*

### 1.2 GCP Infrastructure Cost vs. Revenue (Worst-Case Heavy Commuter)

Your current `functions/main.py` runs in `us-west1` with a 20-second in-memory per-instance stop cache (`CACHE_TTL_SECONDS = 20`). Even for an extreme **99th-percentile Soundly Pro power user**:

- **Usage profile:**
  - `5s` Turbo Refresh open 40 min/day × 22 commute days = ~10,560 requests/mo
  - Home Screen Widget refreshing every 5–15 min (~16 hrs/day awake) = ~4,000 requests/mo
  - 5 Saved Routes refreshing 10 min/day = ~1,100 requests/mo
  - Firestore preference/route sync = ~200 reads + ~60 writes/mo
- **GCP Cost per Heavy Pro User / Month:**
  - Cloud Functions (`us-west1`, 256MB, ~80ms avg with cache hits): ~15,660 invocations ≈ **$0.008 / month** ($0.096 / year)—and shared across riders at popular stops like Westlake/UW due to the 20s cache!
  - Firestore + Secret Manager + BigQuery event logging: **< $0.002 / month**
  - **Total variable GCP cost per heavy Pro user:** **~$0.12 / year** against **$8.49/yr net revenue (~98.6% gross margin)**.
- **Lifetime User Runway:** Even at **$0.12/yr** in GCP usage, a **$33.99 net** Lifetime unlock funds **280+ years** of server calls for that user.
- **Cost Guardrail to Add:** Add lightweight per-IP/per-client rate limiting or Firebase App Check on `get_arrivals` so a rogue script cannot spoof `5s` polling 24/7 outside the app.

---

## 2. StoreKit 2 + GCP (`us-west1`) System Architecture

### 2.1 Why You Need Both On-Device StoreKit 2 AND a GCP Ledger

- **On-Device StoreKit 2 (`Transaction.currentEntitlements`)** is fast, works offline in the Link tunnel (Westlake/Capitol Hill/UW underground!), and cryptographically verifies Apple JWS receipts locally.
- **GCP Backend Ledger (Cloud Functions + Firestore + BigQuery)** is required for:
  1. **Responding to Apple `CONSUMPTION_REQUEST` webhooks** to defend against fraudulent Lifetime/Annual refunds.
  2. **Server-granted VIP / Comp accounts** that work across devices without violating App Store rules.
  3. **Audit trail & revenue analytics** in BigQuery (MRR, churn, trial/offer conversion, refund rate, billing retry recovery).
  4. **Preventing cross-account entitlement leakage** when multiple Soundly accounts sign in on one device.

### 2.2 Architecture Flow

```mermaid
sequenceDiagram
    participant App as Soundly iOS App
    participant Apple as Apple App Store / StoreKit 2
    participant CF as GCP Cloud Functions (us-west1)
    participant FS as Firestore (entitlements/{uid})
    participant BQ as BigQuery (soundly_billing)

    App->>Apple: purchase(product, appAccountToken: UUIDv5(firebaseUID))
    Apple-->>App: Signed JWS Transaction
    App->>App: Unlock Pro locally (SharedStore + Widget reload)
    App->>CF: POST /sync_entitlement (Firebase ID Token + signedTransactionJWS)
    CF->>CF: Verify Apple Root CA G3 signature + environment
    CF->>FS: Upsert entitlements/{uid}
    CF->>BQ: Append transaction row

    Apple->>CF: POST /apple_asn_webhook (App Store Server Notifications V2)
    CF->>CF: Verify JWS + check idempotency (billing_events/{notificationUUID})
    alt CONSUMPTION_REQUEST (Refund inquiry)
        CF->>FS: Read user tenure & usage metrics
        CF->>Apple: PUT /inApps/v1/transactions/consumption/{txId}
    else SUBSCRIBED / DID_RENEW / DID_FAIL_TO_RENEW / EXPIRED / REFUND
        CF->>FS: Update entitlements/{uid} status & expiresAt
        CF->>BQ: Append lifecycle financial event
    end
    FS-->>App: Snapshot listener updates VIP / cross-device / revoked state
```

### 2.3 Binding Apple Purchases to Firebase Auth (`appAccountToken`)

Apple's receipts do **not** know the user's email or Firebase `uid` unless you pass an `appAccountToken` (a `UUID`) at purchase time.

- **Implementation rule:** Deterministically hash `AuthUser.uid` into a **UUID v5** (using a fixed Soundly namespace UUID) and pass `.appAccountToken(userUUID)` in `product.purchase(options:)`.
- Store `billingAccountUUID` on `entitlements/{uid}` when the user signs in.
- Every future Apple renewal, decline, grace-period entry, or refund webhook from Apple will echo that exact `appAccountToken`, allowing `apple_asn_webhook` in `functions/main.py` to look up the exact Firebase `uid` in `O(1)` time—even when the user's phone is powered off!

### 2.4 Firestore Schema & Security Isolation (`firestore.rules`)

Right now, `firestore.rules` allows authenticated users to write strictly validated preference fields to `users/{userId}`. **Never store client-writable Pro flags on `users/{userId}`.**

Instead, create two server-managed collections:

1. **`entitlements/{userId}`**
   - **Firestore Rules:** `allow get: if request.auth != null && request.auth.uid == userId; allow list, write: if false;` (Only GCP Admin SDK in Cloud Functions can write!).
   - **Fields:**
     - `uid`: `string`
     - `appAccountToken`: `string` (UUIDv5 of `uid`)
     - `isPro`: `bool` (computed effective server status: `active` | `in_grace_period` | `vip_grant`)
     - `plan`: `"free" | "monthly" | "annual" | "lifetime" | "vip"`
     - `status`: `"none" | "active" | "in_grace_period" | "in_billing_retry" | "expired" | "revoked" | "vip"`
     - `environment`: `"Production" | "Sandbox"` *(strictly reject `Sandbox` writes to production `isPro` unless `allowSandbox` test account)*
     - `originalTransactionId`: `string?`
     - `expiresAt`: `timestamp?` (`null` for `lifetime` or permanent `vip`)
     - `gracePeriodExpiresAt`: `timestamp?`
     - `autoRenewEnabled`: `bool`
     - `offerIdentifier`: `string?` (tracks which VIP/discount code converted)
     - `vipGrant`: `{ grantedBy: string, reason: string, expiresAt: timestamp? }?`
     - `updatedAt`: `timestamp`

2. **`billing_events/{notificationUUID}`**
   - **Firestore Rules:** `allow read, write: if false;` (Server-only idempotency & audit log).
   - Apple retries webhooks if your function takes >10s or returns 5xx. Checking `billing_events/{notificationUUID}` inside a Firestore transaction guarantees **exact-once** processing.

### 2.5 Required GCP Secrets (`SecretParam` in `functions/main.py`)

Alongside your existing `OBA_API_KEY`, store these in Google Cloud Secret Manager:
- `APPLE_IAP_PRIVATE_KEY` — Contents of the `.p8` In-App Purchase key generated in App Store Connect (*Users and Access → Integrations → In-App Purchase*).
- `APPLE_IAP_KEY_ID` — 10-character Key ID.
- `APPLE_IAP_ISSUER_ID` — Issuer UUID from App Store Connect.
- `APPLE_BUNDLE_ID` — `net.rozar.soundly` (and `APPLE_APP_ID` numeric ID, required by Apple's JWS verifier in production).

> **Python Library Recommendation:** Use Apple's official **`app-store-server-library`** (`pip install app-store-server-library`) inside `functions/requirements.txt`. It handles Apple Root CA - G3 x5c certificate chain verification, JWS decoding, and `AppStoreServerAPIClient` calls out of the box without hand-rolling JWT/X.509 crypto.

---

## 3. Payment Edge Cases & Failure Modes

### 3.1 Declined Payments, Billing Retry & Billing Grace Period

Credit cards expire or hit travel blocks constantly. If an annual subscriber's card declines at 3:00 AM and their morning transit widget locks up at 7:30 AM, they churn out of frustration instead of updating their card.

**How to configure & handle it:**

1. **Enable "Billing Grace Period" in App Store Connect** (*Subscriptions → Billing Grace Period → Turn On for All Renewals, Paid & Offer*):
   - Apple gives **6 days** on Monthly and **16 days** on Annual subscriptions while Apple's billing engine retries the card automatically.
2. **State 1 — `DID_FAIL_TO_RENEW` (`subtype: GRACE_PERIOD`):**
   - **Pro Access:** **KEEP UNLOCKED (`isPro = true`)**. Both StoreKit 2 (`Transaction.currentEntitlements`) and your GCP `entitlements/{uid}` treat the user as active until `gracePeriodExpiresDate`.
   - **In-App UX:** Show a non-intrusive amber pill in `AccountView` (and optionally a dismissible banner on `HomeTabView`): *"Payment issue with your Apple ID — update payment method before [Date] to keep Soundly Pro."* Button opens `URL(string: "https://apps.apple.com/account/billing")` or `.manageSubscriptionsSheet`.
3. **State 2 — Grace Period Ends, Still in Billing Retry (`DID_FAIL_TO_RENEW` without grace, or `EXPIRED` + `isInBillingRetryPeriod == true`):**
   - Apple continues retrying the card for up to **60 days**, **but** the user no longer has paid service entitlement.
   - **Pro Access:** **Downgrade gracefully (`isPro = false`)** using our non-destructive rules (keep first 2 routes active, lock routes 3+ without deleting, pause widget network calls).
   - **In-App UX:** Show *"Soundly Pro Paused — Fix Payment Method"* CTA so one tap recovers the subscription without re-selecting plans.
4. **State 3 — Card Succeeds Later (`DID_RENEW` with `subtype: BILLING_RECOVERY`):**
   - Apple bills the user, emits `DID_RENEW`, `entitlements/{uid}.isPro` flips back to `true`, `Transaction.updates` fires on launch, and locked routes 3+ + widgets immediately resume.

### 3.2 Refunds, Chargebacks & Fraud Defense (`CONSUMPTION_REQUEST`)

Apple is the Merchant of Record: users request refunds at `reportaproblem.apple.com`, not from you. Without defense, bad actors sometimes buy a **$39.99 Lifetime** unlock, use it for weeks, and claim "accidental purchase" to Apple.

1. **Automated Refund Defense (`CONSUMPTION_REQUEST` Webhook):**
   - When a user requests a refund, Apple sends `notificationType: "CONSUMPTION_REQUEST"` to `apple_asn_webhook` and waits up to **12 hours** for telemetry before deciding whether to grant or deny the refund.
   - Your GCP Cloud Function immediately queries `users/{uid}` and `entitlements/{uid}` and calls Apple's `send_consumption_information` endpoint with:
     - `deliveryStatus = DELIVERED_AND_WORKING_PROPERLY`
     - `accountTenure` (days since `users/{uid}.createdAt`)
     - `consumptionStatus` (whether they actively configured routes/settings)
     - `lifetimeDollarsPurchased` & `lifetimeDollarsRefunded`
     - `refundPreference = DECLINE` *(for accounts that actively used Pro features without error, or `GRANT` if you wish to be lenient within 24 hours)*.
2. **When Apple Grants a Refund (`REFUND` Webhook & `revocationDate`):**
   - **Server side:** `apple_asn_webhook` receives `notificationType: "REFUND"` (`revocationReason`: `0` = other/remorse, `1` = app issue). Set `entitlements/{uid}.status = "revoked"`, `isPro = false`, and write a negative revenue adjustment row to BigQuery (`soundly_billing.events`) so your net revenue dashboard stays accurate.
   - **Client side:** StoreKit 2 automatically excludes any transaction where `transaction.revocationDate != nil` from `Transaction.currentEntitlements` and pushes the revoked transaction to `Transaction.updates`. `SubscriptionManager` immediately clears `SharedStore.isProUnlocked`, stops active Live Activities, and reloads `TransitWidget`.
3. **Refund Reversal (`REFUND_REVERSED`):**
   - Rare case where a bank chargeback/dispute is resolved back in Apple's favor. Webhook restores `status = "active"` and `isPro = true`.

### 3.3 The "Lifetime Double-Billing" Trap (Critical Edge Case!)

In Apple's App Store architecture, **Auto-Renewable Subscriptions** (`monthly`, `annual`) and **Non-Consumables** (`lifetime`) live in separate buckets.

- **The Trap:** If a user currently on `$0.99/mo` taps "Upgrade to Commuter Lifetime ($39.99)", Apple **will NOT automatically cancel their `$0.99/mo` subscription!** They will pay $39.99 today *and* keep getting charged $0.99 every month until they notice and get angry.
- **How We Prevent It:**
  1. **Before Purchase:** If `subscriptionManager.activePlan` is `.monthly` or `.annual` with `autoRenewEnabled == true`, selecting `Lifetime` shows a clear notice: *"Buying Commuter Lifetime unlocks Soundly Pro forever. Right after purchase, tap 'Manage Subscription' to turn off auto-renew on your current plan so Apple doesn't bill you again."*
  2. **Immediately After Lifetime Purchase:** Automatically present a confirmation sheet with a one-tap **"Cancel Recurring Billing in App Store"** button (`manageSubscriptionsSheet(isPresented:)`), and keep a reminder banner in `AccountView` if `entitlements/{uid}` detects both `lifetime` + an `autoRenewEnabled == true` subscription!

### 3.4 Upgrades, Crossgrades & Downgrades Between Subscriptions

Ensure `monthly` and `annual` are in the **same Subscription Group** in App Store Connect, ranked:
- **Level 1 (Highest):** `net.rozar.soundly.pro.annual`
- **Level 2:** `net.rozar.soundly.pro.monthly`

With that ranking:
- **Monthly → Annual (Upgrade):** Takes effect **immediately**. Apple charges $9.99 and automatically refunds the prorated unused portion of the $0.99 month.
- **Annual → Monthly (Downgrade):** Takes effect **at the end of the current annual billing cycle** (`DID_CHANGE_RENEWAL_PREF`). Do not downgrade their UI label until the annual `expirationDate` passes.

### 3.5 Multi-Account, Shared Device, Family Sharing & Pending Purchases

| Edge Case | What Happens Without Protection | Required Handling in Soundly |
| :--- | :--- | :--- |
| **Account Switching on Same iPhone** | User A buys Pro, signs out of Soundly, User B signs into Soundly on the same phone; `Transaction.currentEntitlements` still sees Apple ID's receipt and syncs Pro onto User B! | Compare `transaction.appAccountToken` against `UUIDv5(currentUser.uid)`. Only bind/upload a StoreKit receipt to Firestore if `appAccountToken == nil` (legacy) or matches `currentUser.uid`. |
| **`originalTransactionId` Collision** | Two Firebase UIDs try to claim the same Apple `originalTransactionId` via `/sync_entitlement`. | Index `originalTransactionId` in `entitlements`. Only the UID matching `appAccountToken` (or the first claimant if `appAccountToken` was nil, with controlled transfer rules) owns that subscription in Firestore. |
| **Ask to Buy / Deferred Payment** | Teen/family account taps Buy; `product.purchase()` returns `.pending` awaiting parent approval. | Show *"Purchase pending approval — Soundly Pro will unlock automatically once approved."* Keep `Transaction.updates` running at app launch in `SoundlyApp.init()` so approval hours later finishes the transaction (`transaction.finish()`) and unlocks Pro. |
| **Family Sharing** | Enabling Family Sharing lets up to 6 household members share one $9.99/yr or $39.99 unlock. | **Recommend keeping Family Sharing OFF** at $9.99/yr (or only enabling if you introduce a $19.99/yr "Household" tier later). If ever enabled, note `transaction.ownershipType == .familyShared`—revoked if they leave the family (`REVOKE`). |
| **Sandbox vs. Production Spoofing** | A TestFlight or Xcode user sends a `Sandbox` signed JWS to production `/sync_entitlement` for $0. | Check `decoded.environment`: in production Firestore, store sandbox tests under `sandboxEntitlement` or ignore `Sandbox` unless `request.auth.token.email` is on your admin allowlist. |
| **Price Increases Later** | Raising Annual from $9.99 → $14.99 in Year 2. | Apple requires explicit user consent (`PRICE_INCREASE` / `PENDING`) if raising by >50% or >$5/mo; smaller infrequent increases only notify users. Track `PRICE_INCREASE` webhooks to monitor opt-outs. |

---

## 4. VIP Members, Friends & Reduced-Price Download Links

> **DECISION LOCKED IN: Using Mechanism A (Subscription Offer Codes) + Mechanism B (App Store IAP Promo Codes).**
> Because both mechanisms issue genuine Apple-signed StoreKit 2 transactions, you do **not** need custom Promotional Offer signing endpoints (Mechanism C) or custom server-side VIP override flags (Mechanism D)—keeping both your iOS client and GCP webhook pipeline dramatically simpler while remaining 100% compliant with App Store Guideline 3.1.1.

> **CRITICAL APP STORE REVIEW WARNING (Guideline 3.1.1):**
> **Never** build a custom `"Enter VIP / Promo Code"` text field inside the iOS app that unlocks Pro without StoreKit. Always use Apple's direct `apps.apple.com/redeem` URLs and Apple's native `.offerCodeRedemption(isPresented:)` system sheet.

Here are the mechanisms analyzed below (**A & B selected**; C & D retained for reference):

### Mechanism A: Apple Subscription Offer Codes *(Best for Reduced-Price VIP Links & 1-Year Free Links)*

Apple lets you generate up to **1,000,000 Offer Codes per quarter** in App Store Connect for `monthly` or `annual` subscriptions—either **Custom Codes** (e.g., `SEATTLEVIP`, `FRIENDS50`) or **One-Time Use Codes** (unique link per person so it can't be leaked on Reddit).

- **What you can offer:**
  - **Seattle Launch Bonus (3–6 Months Free):** Custom codes (`SEATTLE` = 3 months free, `SEATTLE6` = 6 months free, with *Combine with Introductory Offer = No*) before standard $9.99/yr renewal.
  - **Reduced VIP Pricing:** e.g., **$4.99/year** (instead of $9.99/yr) for 1 year or multiple years (*Pay as you go* or *Pay up front*).
  - **Free VIP Period:** e.g., **1 full year FREE** (`SOUNDLYVIPFREE`) before standard renewal (which they can cancel anytime).
- **Direct Clickable Link You Text/Email to VIPs:**
  ```text
  https://apps.apple.com/redeem?ctx=offercodes&id=<YOUR_APP_STORE_ID>&code=<VIP_CODE>
  ```
- **User Experience:**
  1. VIP taps the link on their iPhone in iMessage, Slack, or Email.
  2. Native iOS App Store sheet pops up showing *"Soundly Pro — Special Offer"*, applies the free/discounted price, and prompts them to download/open Soundly if they don't have it installed yet!
  3. Also add Apple's native `.offerCodeRedemption(isPresented:)` sheet link inside `SoundlyProPaywallView` (*"Redeem Offer Code"*)—Apple **explicitly allows** their system redemption sheet!
- **Limitation:** Offer Codes only work on Auto-Renewable Subscriptions (`monthly` / `annual`), **not** on Non-Consumables (`lifetime`), and Apple caps free offer durations at 1 year per code.

### Mechanism B: App Store Promo Codes *(Best for $0.00 Permanent Lifetime Links — Up to 100 VIPs)*

In App Store Connect (*Services → Promo Codes*), Apple gives you **100 Promo Codes per In-App Purchase product** (resets every 6 months / app version), **including Non-Consumables (`net.rozar.soundly.pro.emerald`)**!

- **Direct Clickable Link You Send to VIPs:**
  ```text
  https://apps.apple.com/redeem?code=<12_CHAR_APPLE_PROMO_CODE>
  ```
- **Why this is great for your inner circle (<100 people):**
  - Grants a **real, permanent StoreKit 2 `net.rozar.soundly.pro.emerald` receipt** tied to their Apple ID forever for **$0.00**.
  - Works offline, survives phone upgrades, requires zero custom code, and shows `offerType` / promo attribution in receipts.
  - *Note:* Apple disables App Store ratings/reviews for users who redeemed an App Store Promo Code (to prevent review manipulation).

### Mechanism C: Apple Promotional Offers *(Best for Permanent Custom VIP Subscription Tiers or Win-Backs)*

If you want specific logged-in users (or churned users) to see a **private discounted price card right inside `SoundlyProPaywallView`** (e.g., *"VIP Commuter Rate: $6.99/year"*):

1. Configure a **Promotional Offer** on `net.rozar.soundly.pro.annual` in App Store Connect.
2. Flag the user's `uid` or email in Firestore (`vipOfferEligible: "vip_annual_699"`).
3. When that user opens the paywall, Soundly calls a GCP Cloud Function (`sign_promotional_offer`) which signs a cryptographic nonce/timestamp using `APPLE_IAP_PRIVATE_KEY` (`.p8`) and returns `Product.PurchaseOption.promotionalOffer(...)`.
4. Only users signed by your GCP backend can purchase at that reduced price!

### Mechanism D: Server-Side Firestore VIP Comp (`entitlements/{uid}.vipGrant`) *(Unlimited Permanent Free VIPs)*

If you have >100 VIPs (beta testers, Sound Transit staff, press, friends) who you want to comp **permanently for free** without burning your 100 Apple Promo Codes:

- **How it works:**
  - Since Soundly already requires/supports Firebase Auth (`Email`, `Google`, `Apple`), `SubscriptionManager` computes:
    ```swift
    var isPro: Bool { storeKitIsPro || remoteFirestoreEntitlement.isVIPActive }
    ```
  - You grant VIP status **outside the iOS UI**:
    - **Option 1 (Zero web UI):** Run a quick local admin script (`python3 scripts/grant_vip.py marcus.friend@gmail.com --reason "Founding Beta Tester"`) that looks up their Firebase Auth UID and sets `entitlements/{uid}.vipGrant = { active: true, expiresAt: null }`. Next time they open Soundly, Firestore's snapshot listener flips `SharedStore.isProUnlocked = true` and unlocks Widgets, Live Activities, and Unlimited Routes automatically!
    - **Option 2 (Private VIP Web Claim Link):** Host a tiny static page on Firebase Hosting (`https://soundly.rozar.net/vip?token=<ONE_TIME_JWT>`) where a VIP signs in with their Soundly account on Safari; a GCP Cloud Function validates the single-use token, writes `entitlements/{uid}.vipGrant`, and redirects them to `soundly://vip-activated` (which refreshes their entitlement—no purchasing UI or code entry inside the iOS app!).
- **App Review Compliance:** 100% compliant with Guideline 3.1.1 (cross-platform / server-assigned account entitlements are permitted as long as there is no in-app code field or external-purchase link inside the iOS app).

### Quick Decision Guide for VIPs

| Goal | Best Mechanism |
| :--- | :--- |
| Give 1–100 close friends/family **Lifetime Pro for $0** via a single link | **Mechanism B:** App Store IAP Promo Code link (`apps.apple.com/redeem?code=...`) |
| Send a link giving **50% off Annual ($6.99–$7.99/yr)** or **6–12 months Free** to hundreds of riders/Reddit/beta testers | **Mechanism A:** Subscription Offer Code link (`apps.apple.com/redeem?ctx=offercodes...`) |
| Permanently comp specific accounts by email/link without limits | **Mechanism D:** Server-side `entitlements/{uid}.vipGrant` |

---

## 5. Accounting, Tax, Payouts & BigQuery Ledger

1. **Sales Tax & VAT:** Apple acts as **Merchant of Record** globally—Apple calculates, collects, and remits WA state retail sales tax (and international VAT/GST) before calculating your 85% / 70% share. You never remit sales tax on App Store IAPs yourself.
2. **Payout Timing & Cash Flow:** Apple pays on its **Fiscal Calendar** (roughly ~33 days after the close of each Apple fiscal month, subject to minimum payout threshold once banking + W-9 tax forms are active in *App Store Connect → Agreements, Tax, and Banking*).
3. **BigQuery Financial Table (`soundly_billing.events`):**
   Since your GCP project already uses BigQuery in `functions/main.py` (`collect_arrivals`), streaming every verified App Store Server Notification V2 event into `soundly_billing.events` gives you SQL queries for:
   - `notification_uuid`, `event_timestamp`, `notification_type`, `subtype`
   - `uid` (via `appAccountToken`), `product_id`, `original_transaction_id`, `transaction_id`
   - `price_millis`, `currency` (Apple includes exact `price` in milli-units and `currency` right inside the V2 JWS transaction payload!)
   - `offer_type`, `offer_identifier`, `environment`, `revocation_reason`

---

## 6. GCP & App Store Financial Implementation Checklist

- [ ] **Apple Agreements & Small Business Program:** Complete Paid Apps Agreement, W-9, and bank account in App Store Connect; apply for the **15% Small Business Program**.
- [ ] **Create Products in App Store Connect:**
  - Subscription Group `Soundly Pro`: `net.rozar.soundly.pro.annual` ($9.99, Rank 1, 1-Month Free Introductory Offer) and `net.rozar.soundly.pro.monthly` ($0.99, Rank 2).
  - Enable **Billing Grace Period** (All Renewals).
  - Non-Consumable IAP: `net.rozar.soundly.pro.emerald` ($39.99).
- [ ] **Generate Apple IAP `.p8` Key:** Store `APPLE_IAP_PRIVATE_KEY`, `APPLE_IAP_KEY_ID`, and `APPLE_IAP_ISSUER_ID` in GCP Secret Manager (`firebase functions:secrets:set ...`).
- [ ] **Update `firestore.rules`:** Add read-only owner rule for `entitlements/{userId}` and deny all client access to `billing_events/{eventId}` *(author via `firestore-rules-author`)*.
- [ ] **Deploy GCP Billing Functions (`functions/main.py` / `functions/billing.py` in `us-west1`):**
  - `sync_entitlement` (authenticated client JWS verification + Firestore upsert).
  - `apple_asn_webhook` (App Store Server Notifications V2 JWS verification, idempotency check, `CONSUMPTION_REQUEST` refund defense responder, `entitlements/{uid}` state machine, and BigQuery insert).
- [ ] **Configure Webhook URLs in App Store Connect:** Point both *Production Server URL* and *Sandbox Server URL* (*App Information → App Store Server Notifications → Version 2*) to your `us-west1` `apple_asn_webhook` HTTPS endpoint.
- [ ] **Create VIP Offer & Promo Codes (Mechanisms A & B):** Generate Subscription Offer Codes (discounted/free Monthly & Annual links) and IAP Promo Codes ($0 Lifetime links) in App Store Connect, and wire `.offerCodeRedemption(isPresented:)` into `SoundlyProPaywallView`.
