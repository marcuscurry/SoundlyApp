# Soundly Free vs. Pro Tier Plan

This document defines the product boundary, StoreKit 2 architecture, UI gating rules, and implementation checklist for splitting Soundly into **Free** and **Soundly Pro** tiers.

---

## 1. Capability Split

| Capability | Free Tier | Soundly Pro |
| :--- | :--- | :--- |
| **Live Station Arrivals & Service Alerts** | Full access (`1 Line`, `2 Line`, `All Rail`) | Full access |
| **Nearby Station (GPS) & Quick Start** | Included | Included |
| **Cloud Sync, Account & Custom Avatar** | **Included** (Firestore sync + profile photo) | **Included** + Pro membership badge |
| **Saved Routes** | **Up to 2 routes** + **Custom Labels** | **Unlimited routes** + **Custom Icons & Emojis** |
| **Home Screen Widgets** | None (shows Pro unlock state; zero network calls) | **Small & Medium Dual-Direction Widgets** |
| **Watch a Train (departure notification)** | **Included** (Home swipe + Saved Routes chips) | Included |
| **Live Activities & Dynamic Island** | **Included** | Included |
| **Auto-Refresh Interval** | Manual pull-to-refresh, `Off`, `30s`, `60s` | **`5s` & `10s` Turbo Refresh** |
| **Station Selection** | All bundled `1 Line` & `2 Line` stations | **Manual OneBusAway Stop IDs** (`Advanced Stop ID`) |
| **Appearance** | `System` default | **`Light` & `Dark` theme overrides** |

---

## 2. Pricing & StoreKit 2 Products

All products are scoped under the `net.rozar.soundly` bundle identifier:

| Plan | Product ID | Type | Recommended Price | Notes |
| :--- | :--- | :--- | :--- | :--- |
| **Soundly Umbrella (Free)** | *(Default tier)* | Free | $0.00 | Live arrivals, GPS, Cloud Sync & up to 2 saved routes |
| **Soundly Pro: Explorer** | `net.rozar.soundly.pro.monthly` | Auto-Renewable Subscription | $0.99 / month | Low-friction impulse entry tier ($11.88/yr annualized; no baseline trial) |
| **Soundly Pro: Commuter** | `net.rozar.soundly.pro.annual` | Auto-Renewable Subscription | $9.99 / year | Default selected ("Best Value · 2 Months Free" — ~$0.83/mo, less than a third of a Link fare) + **1-Month Free** baseline trial |
| **Soundly Pro: Emerald** | `net.rozar.soundly.pro.emerald` | Non-Consumable | $39.99 one-time | Lifetime Emerald City unlock (4x Annual anchor) |
| **Seattle Launch Bonus** | Offer Code (`SEATTLE` / `SEATTLE6`) | Subscription Offer Code on `annual` | **3–6 Months Free**, then $9.99/yr | Set *Combine with Introductory Offer = No* in App Store Connect |

> Production pricing and localization load dynamically from App Store Connect via StoreKit 2 (`Product.displayPrice`). See `PRO_FINANCIAL_AND_GCP_ARCHITECTURE.md` for full financial modeling, GCP webhook architecture, refund/decline handling, and VIP discount links.

---

## 3. Non-Destructive Downgrade & Expiration Rules

If a Soundly Pro subscriber cancels or lets their subscription expire after configuring Pro features, **no user data or synced Firestore preferences are deleted**:

- **Saved Routes (3+ routes):** Routes 1 and 2 remain active, refresh live estimates, and can be edited. Routes 3+ stay persisted in `savedRoutesJson` (and synced in Firestore) inside a read-only **"Locked Routes"** section—they do not trigger background OneBusAway proxy calls, can still be deleted via context menu, and immediately unlock again if the user resubscribes.
- **Custom Route Icons / Emojis:** Stored `symbol` values remain intact in JSON, while `SavedRouteCard` renders the default train icon (`tram.fill`) whenever `!isPro`.
- **Auto-Refresh Interval (`5s` / `10s`):** Runtime polling clamps `5s` and `10s` to `30s` while on Free without overwriting the stored preference unnecessarily.
- **Appearance (`Light` / `Dark`):** Runtime `preferredColorScheme` resolves to `System` (`nil`) while on Free.
- **Live Activities:** Free for everyone, so nothing is ended when Pro entitlement is revoked.
- **Home Screen Widgets:** `TransitWidget` checks `SharedStore` before calling `TransitAPI`—when `!isPro`, it skips network calls completely and displays a clean Pro unlock card that deep-links to `soundly://pro`.

---

## 4. Architecture & File Plan

### New Files

1. `App/Shared/Models/ProEntitlement.swift` *(shared between `Soundly` and `TransitWidget`)*
   - Product ID constants and `ProPlanKind` (`free`, `monthly`, `annual`, `lifetime`).
   - `PaywallEntryTrigger` enum to customize paywall header copy for the exact feature tapped (`.liveActivity`, `.savedRoutesLimit`, `.customRouteIcons`, `.turboRefresh`, `.appearance`, `.manualStopID`, `.widgetDeepLink`, `.settingsBanner`, `.accountBadge`).
   - `ProAccessRules` pure helpers (`freeSavedRouteLimit = 2`, `isProEnabled(in:)`, `effectiveAutoRefreshInterval`, `effectiveAppTheme`, `effectiveRouteSymbol`, `partitionedRoutes`).

2. `App/Services/SubscriptionManager.swift`
   - `@MainActor @Observable final class SubscriptionManager`
   - Loads StoreKit `Product`s, listens to `Transaction.updates`, and verifies `Transaction.currentEntitlements` on launch and foregrounding.
   - Handles `purchase(_:)`, `restorePurchases()`, and writes `isProUnlocked` into `SharedStore.defaults` (`group.net.rozar.soundly`) + reloads `TransitWidget` timelines on change.
   - Supports `#if DEBUG` override (`StoreKit`, `Force Free`, `Force Pro`) for one-tap local testing.

3. `App/Views/Pro/SoundlyProPaywallView.swift`
   - Native Liquid Glass paywall sheet using `LiquidGlassModifiers`.
   - Contextual hero header, Pro feature list, interactive Annual / Monthly / Lifetime plan selector cards, primary purchase button, **Redeem Offer Code** button (Apple's native `.offerCodeRedemption(isPresented:)` sheet for Mechanism A/B VIP codes), Restore Purchases, Manage Subscription sheet (including post-Lifetime-purchase prompt if an auto-renewing plan is active), and Privacy/Terms links.

4. `SoundlyPro.storekit`
   - Local Xcode StoreKit Configuration file wired into `Soundly.xcscheme` for offline Simulator testing of purchases, renewals, restores, and expirations.

### Existing Files to Update

- `App/Shared/Services/SharedStore.swift`
  - Add `isProUnlockedKey` and `debugProOverrideKey` (keep `isProUnlockedKey` preserved during `resetUserSessionData`).
- `App/SoundlyApp.swift` & `App/Views/Auth/RootAuthGateView.swift`
  - Inject `SubscriptionManager` into the SwiftUI environment, apply `effectiveAppTheme`, and route `soundly://pro` widget deep links to the paywall.
- `App/ContentView.swift`
  - Apply `effectiveAppTheme`, present paywall from deep links, and restrict background `loadSavedRouteEstimates` polling to active routes (max 2 when Free).
- `App/HomeTabView.swift`
  - Allow watching a train (departure notification + Live Activity) on Free; no paywall on the bell/swipe action.
  - Use `effectiveAutoRefreshInterval` in the live arrival refresh loop.
- `TransitWidget/TransitWidget.swift`
  - Add `.lockedPro` state in `Provider.getTimeline` before any `TransitAPI` call when `!isPro`, rendering Small and Medium Pro unlock views with `.widgetURL(URL(string: "soundly://pro"))`.
- `App/SavedRoutesTabView.swift`
  - Allow up to 2 routes and full **Custom Label** editing on Free.
  - Gate adding a 3rd+ route (`trigger: .savedRoutesLimit`), gate non-default icons & custom emojis in `SavedRouteEditorView` (`trigger: .customRouteIcons`), render locked 3+ routes on downgrade, and show `"X of 2 free routes"` status copy.
- `App/SettingsTabView.swift`
  - Add top **Soundly Pro** status/upgrade card.
  - Gate `Light`/`Dark` appearance and `5s`/`10s` refresh intervals when Free.
  - Add `#if DEBUG` Developer Tier Override section (`StoreKit` / `Force Free` / `Force Pro`).
- `App/StationPickerView.swift`
  - Gate the `Advanced Stop ID` manual entry section behind Pro (`trigger: .manualStopID`), keeping all `1 Line` and `2 Line` stations and search free.
- `App/Views/Auth/AccountSettingsSectionView.swift`
  - Keep Account, Profile Photo, and Cloud Sync 100% Free; add a subtle `Free Plan` / `Soundly Pro` membership pill to upgrade or manage subscriptions.
- `App/AppAnalytics.swift` & `SoundlyTests/SoundlyTests.swift`
  - Add privacy-safe paywall/purchase analytics events and unit tests covering all `ProAccessRules` behaviors and downgrade edge cases.

---

## 5. VIP & Discount Distribution (Locked In: Mechanisms A & B)

VIP and discounted access use **100% native Apple StoreKit 2 redemptions** (no custom server-side VIP flags or `.p8` promotional signature endpoints needed):

- **Mechanism A — Subscription Offer Codes (`monthly` / `annual`):** Up to 1,000,000 custom or one-time codes/quarter for discounted rates (e.g., $4.99/yr) or free periods (up to 1 year free) via `https://apps.apple.com/redeem?ctx=offercodes&id=<APP_STORE_ID>&code=<CODE>` or the in-app `.offerCodeRedemption(isPresented:)` sheet.
- **Mechanism B — App Store IAP Promo Codes (`lifetime`):** Up to 100 one-time codes per version for permanent $0.00 `net.rozar.soundly.pro.emerald` unlocks via `https://apps.apple.com/redeem?code=<PROMO_CODE>`.
- **Client Requirement:** `SubscriptionManager` must start its `Transaction.updates` listener immediately on launch (`SoundlyApp.init()`) so codes redeemed externally via `apps.apple.com/redeem` links unlock Soundly Pro and reload `TransitWidget` the instant the user opens the app.

---

## 6. Implementation Checklist

- [x] Add `ProEntitlement.swift` and `SharedStore` entitlement keys
- [x] Implement `SubscriptionManager.swift` with StoreKit 2 + `SoundlyPro.storekit` scheme config
- [x] Build `SoundlyProPaywallView.swift` and `soundly://pro` deep-link handling
- [x] Gate `TransitWidget` with zero-network `.lockedPro` state when Free
- [x] Watching trains and Live Activities & Dynamic Island are free (no gate on `HomeTabView` / `SettingsTabView`; the `.liveActivity` paywall trigger is currently unused)
- [x] Enforce 2-route Free cap + Pro custom icons/emojis on `SavedRoutesTabView` & `ContentView`
- [x] Gate `5s`/`10s` Turbo Refresh, `Light`/`Dark` Appearance, and `Advanced Stop ID`
- [x] Add Pro membership badge in `AccountView` (keeping Cloud Sync & Profile free) and `#if DEBUG` tier switcher in `SettingsTabView`
- [x] Add unit tests in `SoundlyTests.swift` and verify `Soundly` + `TransitWidget` builds & tests pass
