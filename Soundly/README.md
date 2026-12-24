# Soundly

Seattle Link light rail tracker for iPhone, with Home Screen widgets, Live Activities, and cloud sync.

Soundly 1.0 is scoped to **1 Line and 2 Line** arrivals (iOS 17.0+, iPhone only). Bus, ferry, and Mac expansion are deferred until the station and widget flow is reliable in TestFlight.

| | |
| :--- | :--- |
| App bundle ID | `net.rozar.soundly` |
| Widget bundle ID | `net.rozar.soundly.TransitWidget` |
| App Group | `group.net.rozar.soundly` |
| Version | 1.0 |

## Features

- **Live arrivals** grouped by direction for 1 Line, 2 Line, or All Rail, with pull-to-refresh, auto-refresh, and friendly empty/error/stale states.
- **Stations**: bundled 1 Line and 2 Line stops, nearby-station lookup (on-device location), and Quick Start onboarding.
- **Service alerts** from Sound Transit / OneBusAway.
- **Saved Routes** with a map carousel, trip planner, and direction swap.
- **Accounts & cloud sync**: Sign in with Apple, Google, or Email/Password (Firebase Auth). Station, saved routes, preferences, and avatar sync via Firestore. Account deletion is in Settings.
- **Ride Stats**: opt-in, on-device-only trip, distance, and station stats.
- **Feedback**: in-app bug reports, feature ideas, and arrival accuracy ratings.
- **Widgets & Live Activities** (WidgetKit / ActivityKit) with a shared timeline provider.
- **Customization**: app icons, themes, widget train styles.
- **Soundly Pro** (StoreKit 2): see [PRO_TIER_PLAN.md](PRO_TIER_PLAN.md).

### Free vs. Pro (summary)

| | Free | Pro |
| :--- | :--- | :--- |
| Live arrivals, alerts, GPS, cloud sync | ✅ | ✅ |
| Saved routes | 2 | Unlimited + custom icons |
| Widgets | Pro unlock card only (no network calls) | Small & Medium |
| Watch a train (notification) | ✅ | ✅ |
| Live Activities & Dynamic Island | ✅ | ✅ |
| Auto-refresh | Off / 30s / 60s | + 5s / 10s |
| Manual stop IDs, Light/Dark override | — | ✅ |

Products: `net.rozar.soundly.pro.monthly` (Explorer), `.annual` (Commuter), `.emerald` (lifetime). Local testing uses [SoundlyPro.storekit](SoundlyPro.storekit).

## Repository Layout

This project lives in a monorepo; the iOS app is in `Soundly/`.

```
SeattleTransitTracker/
├── Soundly/               iOS app (this folder)
│   ├── App/               SwiftUI app
│   │   ├── Views/         Auth, Pro, SavedRoutes, Stats, Feedback, Shared
│   │   ├── Services/      Auth, subscriptions, profile sync, ride stats, feedback
│   │   ├── Models/        Ride stats and feedback models
│   │   └── Shared/        Models + services shared with the widget (TransitAPI, SharedStore, LiveActivityManager)
│   ├── TransitWidget/     WidgetKit extension
│   ├── SoundlyTests/ and SoundlyUITests/
│   └── IconComposer/      App icon sources
├── functions/             Firebase Cloud Functions (Python)
├── dataform/              BigQuery Silver/Gold transforms
├── scripts/               Dev helpers
├── SoundlyVault/          Planning notes and roadmap
└── firebase.json, firestore.rules, firestore.indexes.json
```

## Backend

`functions/main.py` defines:

| Function | Trigger | Purpose |
| :--- | :--- | :--- |
| `get_arrivals` | HTTPS | Arrivals proxy; validates `stopId`, caches, hides the OneBusAway key, redacts keys in logs |
| `collect_arrivals` | Every minute (skips ~2–4 AM PT) | Archives raw 1/2 Line snapshots to GCS and BigQuery (Bronze) |
| `sync_static_gtfs` | Daily 03:15 PT | Syncs Sound Transit static GTFS when the SHA-256 changes |
| `transform_silver_elt` | Hourly at :05 | Bronze → Silver tables |
| `transform_gold_elt` | Daily 03:30 PT | Gold marts and 36h static-schedule fallback export to Firestore |

Collection and ELT jobs run only when `COLLECT_ENABLED=true`. Dataform definitions are in `dataform/definitions`. Provision ELT resources with `scripts/provision_transit_elt.py`. Architecture and cost details: [PRO_FINANCIAL_AND_GCP_ARCHITECTURE.md](PRO_FINANCIAL_AND_GCP_ARCHITECTURE.md).

## Runtime Config

- `TRANSIT_PROXY_BASE_URL`: URL of the `get_arrivals` proxy. **Required in production.**
- Debug simulator builds can also read `TRANSIT_PROXY_BASE_URL`, `OBA_API_KEY`, or `ONEBUSAWAY_API_KEY` from the repo-root `.env`. Direct API keys are debug-only so release bundles never contain one.
- `App/GoogleService-Info.plist` configures Firebase (Auth, Firestore, Analytics, Crashlytics). It is git-ignored; download your own from the Firebase console.

Launch Xcode so the app and widget inherit `.env`:

```sh
./scripts/open_xcode_with_env.sh   # from the monorepo root
python3 scripts/fetch_arrivals.py roosevelt-south   # sanity-check the API key
```

## Build & Test

1. Open `Soundly.xcodeproj` in Xcode 15+ and select a development team.
2. Make sure the `group.net.rozar.soundly` App Group exists for both bundle IDs.
3. Build and run (⌘R); run tests with ⌘U.

## Remaining Before Release

- Verify every bundled stop ID against live OneBusAway data.
- Deploy `get_arrivals` with `OBA_API_KEY` stored as a secret.
- Publish the privacy policy (`https://www.rozar.net/soundly/privacy`), support URL (`https://www.rozar.net/soundly#support`), screenshots, review notes, and privacy labels.

## Related Docs

- [PRIVACY.md](PRIVACY.md): privacy policy
- [RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md): 1.0 launch gates
- [PRO_TIER_PLAN.md](PRO_TIER_PLAN.md): Free vs. Pro, StoreKit, downgrade rules
- [PRO_FINANCIAL_AND_GCP_ARCHITECTURE.md](PRO_FINANCIAL_AND_GCP_ARCHITECTURE.md): financials, GCP, webhooks
- [APPLE_DEVELOPER_AND_ROZAR_WALKTHROUGH.md](APPLE_DEVELOPER_AND_ROZAR_WALKTHROUGH.md): Apple Developer setup

Data: Sound Transit and OneBusAway Puget Sound.
