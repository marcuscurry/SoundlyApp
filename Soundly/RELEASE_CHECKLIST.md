# Soundly 1.0 Release Checklist

This checklist maps to `../SoundlyVault/production-readiness-breakdown.md`.

## Engineering Gate

- [ ] Release build archives for the Soundly app target.
- [ ] Release build archives for the TransitWidget extension.
- [ ] App and widget fetch arrivals through `TRANSIT_PROXY_BASE_URL`.
- [ ] No OneBusAway API key is present in the release app bundle or scheme.
- [ ] Unit tests pass.
- [ ] UI smoke tests pass.
- [ ] Every bundled 1 Line and 2 Line stop ID has been verified against live OneBusAway data.

## Apple Platform Gate

- [ ] App bundle ID is registered as `net.rozar.soundly`.
- [ ] Widget bundle ID is registered as `net.rozar.soundly.TransitWidget`.
- [ ] App Group `group.net.rozar.soundly` is registered for both bundle IDs.
- [ ] App Group sharing works on a signed physical device.
- [ ] Widget appears after install and updates after station selection.
- [ ] Minimum iOS version is intentionally set to iOS 17.0.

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

- [ ] Sign in with Apple, Google, and Email/Password work on a release build.
- [ ] Delete Account removes Firestore data, avatar, and local Ride Stats.
- [ ] `firestore.rules` and indexes are deployed.
- [ ] StoreKit products (`monthly`, `annual`, `emerald`) are approved in App Store Connect and Restore Purchases works.
- [ ] Free-tier downgrade behavior matches `PRO_TIER_PLAN.md` (locked routes, no widget network calls).
- [ ] Privacy labels cover Firebase Auth, Firestore, Analytics, Crashlytics, and feedback diagnostics.
