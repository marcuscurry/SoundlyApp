# Soundly 1.0 Release Checklist

This checklist maps to `../SoundlyVault/production-readiness-breakdown.md`.

**Current status (Dec 11, 2026):** Internal TestFlight testing in progress. Next milestone: external TestFlight (Beta App Review), then App Store submission.

## Engineering Gate

- [x] Release build archives for the Soundly app target. *(uploaded to TestFlight)*
- [x] Release build archives for the TransitWidget extension. *(uploaded to TestFlight)*
- [x] App and widget fetch arrivals through `TRANSIT_PROXY_BASE_URL`. *(both Info.plists point at `us-west1-soundly-prod-515523` `get_arrivals`)*
- [x] No OneBusAway API key is present in the release app bundle or scheme. *(verified Info.plists, shared schemes, `#if DEBUG` direct-key guard in `TransitAPI`, and Dec 7 `.xcarchive` have no `OBA_API_KEY`/`.env`)*
- [ ] Uncommitted `feature-enhancements` work (Commute Alerts, proxy/ELT changes) is either merged and in a TestFlight build or deferred past 1.0. *(committed on `feature-enhancements`; pending merge to `main` and new TestFlight build)*
- [x] Unit tests pass. *(116/116 `SoundlyTests` and 27/27 `functions` Python tests pass)*
- [x] UI smoke tests pass. *(6/6 `SoundlyUITests` pass on iOS 27.2 simulator)*
- [x] Every bundled 1 Line and 2 Line stop ID has been verified against live OneBusAway data. *(72/72 unique 1 Line and 2 Line stop IDs verified via `get_arrivals` proxy and OBA stop metadata)*

## Apple Platform Gate

- [x] App bundle ID is registered as `net.rozar.soundly`.
- [x] Widget bundle ID is registered as `net.rozar.soundly.TransitWidget`.
- [x] App Group `group.net.rozar.soundly` is registered for both bundle IDs. *(present in both entitlements files; build signs for TestFlight)*
- [ ] App Group sharing works on a signed physical device. *(verify with internal testers)*
- [ ] Widget appears after install and updates after station selection. *(verify with internal testers)*
- [x] Minimum iOS version is intentionally set to iOS 17.0.

## TestFlight Gate

- [x] Build uploaded and available to internal testers.
- [x] In-app feedback (shake/screenshot/settings) writes to Firestore `feedback` collection.
- [ ] Internal feedback and Crashlytics issues triaged; blocking bugs fixed in a new build.
- [ ] Sandbox purchase, renewal, restore, and expiry → free-tier downgrade tested on TestFlight.
- [ ] Demo reviewer account created in Firebase Auth (email/password).
- [ ] Beta App Description, feedback email, privacy policy URL, and sign-in info filled in.
- [ ] External group / public link approved through Beta App Review.

## Product Gate

- [ ] A first-time user can choose a 1 Line or 2 Line station without developer knowledge.
- [ ] Location-denied, no-network, no-arrivals, and API-outage states are graceful.
- [ ] Selected-station arrivals are grouped by direction.
- [ ] Long station names and large text remain readable in app and widget.
- [ ] App icon and required App Store screenshots are final.
- [ ] App Store description, subtitle, keywords, category, support URL, marketing URL, and review notes are final.

## Compliance Gate

- [ ] Privacy policy is published at the App Store privacy URL.
- [ ] App Privacy labels match the implementation.
- [ ] Location usage string accurately describes nearby-station behavior.
- [ ] Review notes explain location use, widget behavior, sign-in options (Apple/Google/email) with a demo account, Soundly Pro IAP, and OneBusAway data source.

## Operations Gate

- [ ] Firebase proxy is deployed with the OneBusAway key stored outside the app bundle.
- [ ] Proxy logs show successful requests, cache hits, and upstream failures.
- [ ] Backend latency and upstream failure monitoring are visible during review.
- [ ] Hotfix and rollback steps are known before external TestFlight.

## Accounts & Pro Gate

- [ ] Paid Apps Agreement is Active (tax, banking, contacts) and Small Business Program enrolled.

- [ ] Sign in with Apple, Google, and Email/Password work on a release build.
- [ ] Delete Account removes Firestore data, avatar, and local Ride Stats.
- [ ] `firestore.rules` and indexes are deployed.
- [ ] StoreKit products (`monthly`, `annual`, `emerald`) are approved in App Store Connect and Restore Purchases works.
- [ ] Free-tier downgrade behavior matches `PRO_TIER_PLAN.md` (locked routes, no widget network calls).
- [ ] Privacy labels cover Firebase Auth, Firestore, Analytics, Crashlytics, and feedback diagnostics.
