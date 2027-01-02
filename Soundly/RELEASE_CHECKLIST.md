# Soundly 1.0 App Store Release Checklist

**Current status (Jan 2, 2027):** Preparing **Soundly 1.0 (Build 14)** for App Store submission.
**1.0 Launch Scope:** Free 1.0 release (`isPaywallEnabled = false`, `isPublicBetaProUnlocked = false`, no `"BETA"` badges). Uncommitted Tabbed Meridian widget work is stashed for `1.0.1`.

## Engineering Gate

- [x] `feature-enhancements` merged to `main` and deferred 1.0.1 widget work stashed (`git stash`: *"defer: Tabbed Meridian widget changes for 1.0.1"*).
- [x] Beta flags & badges removed for App Store Review (`ProAccessRules.isPublicBetaProUnlocked = false`, `SubscriptionManager.isPublicBetaProGrantActive` gated on beta flag, `AppDistributionEnvironment.displayBadge` returns `nil` on `.testFlight` and `.appStore`).
- [x] Build number bumped to `14` (`MARKETING_VERSION = 1.0`, `CURRENT_PROJECT_VERSION = 14`) across all targets.
- [x] Release build succeeds for `Soundly` and `TransitWidget` (`xcodebuild -configuration Release`, including `-validate-for-store`).
- [x] App and widget fetch arrivals through `TRANSIT_PROXY_BASE_URL` (`us-west1-soundly-prod-515523` `get_arrivals`).
- [x] No OneBusAway API key is present in the release app bundle or scheme.
- [x] Core unit tests pass (`104/104 SoundlyTests` + `12/12 CommuteAlertPlannerTests` = `116/116` on iPhone 17 Pro simulator).
- [x] Every bundled 1 Line and 2 Line stop ID verified against live OneBusAway data (`72/72`).
- [ ] Run `SoundlyUITests` smoke suite on simulator before archiving.
- [ ] Archive **1.0 (Build 14)** in Xcode Organizer and upload to App Store Connect.

## Apple Platform Gate

- [x] App bundle ID registered as `net.rozar.soundly`.
- [x] Widget bundle ID registered as `net.rozar.soundly.TransitWidget`.
- [x] App Group `group.net.rozar.soundly` registered in both entitlements files.
- [x] Privacy manifests (`PrivacyInfo.xcprivacy`) present for both `Soundly` and `TransitWidget`.
- [x] Minimum iOS version set to `iOS 17.0` and `ITSAppUsesNonExemptEncryption = false`.
- [ ] Final sanity check of Build 14 on a physical iPhone (Guest Mode, Home Screen widget sync via App Group, Live Activity, location prompt, Sign in with Apple / Google / Email, and Delete Account).

## App Store Connect & Product Gate

- [ ] App icon and required App Store screenshots (6.9" / 6.7" iPhone) uploaded and final.
- [ ] App Store listing copy final: Name, Subtitle, Promotional Text, Description, Keywords, Category (`Navigation` / `Travel`), Support URL (`https://www.rozar.net/soundly/#support`), Marketing URL (`https://www.rozar.net/soundly/`), Privacy Policy URL (`https://www.rozar.net/soundly/privacy/`).
- [ ] Age Rating questionnaire completed.
- [ ] App Review Information filled in:
  - Demo reviewer email/password account (or note that Guest Mode requires no sign-in, plus optional demo credentials for testing Cloud Sync & Account Deletion).
  - Notes explaining on-device location usage (nearest station + optional Ride Stats geofences), Home Screen widgets & Live Activities, OneBusAway data source, and that Soundly 1.0 is completely free with no in-app purchases active.
- [ ] Export compliance confirmed (`ITSAppUsesNonExemptEncryption = false`).

## Compliance & Privacy Gate

- [x] Privacy policy drafted in `PRIVACY.md` and matches current implementation (Guest Mode, optional Firebase Auth/Firestore sync, on-device GPS/Ride Stats, Firebase Analytics/Crashlytics, in-app feedback).
- [ ] Live privacy policy verified at `https://www.rozar.net/soundly/privacy/`.
- [ ] App Store Connect App Privacy nutrition labels match `App/PrivacyInfo.xcprivacy` (Firebase Auth/Firestore linked data, unlinked Analytics/Crashlytics, no tracking).
- [x] Location usage strings (`NSLocationWhenInUseUsageDescription`, `NSLocationAlwaysAndWhenInUseUsageDescription`) accurately describe nearest-station & optional Ride Stats behavior.

## Operations & Launch Gate

- [x] Firebase proxy deployed with the OneBusAway key stored outside the app bundle.
- [x] `firestore.rules` updated for in-app feedback & user profiles.
- [ ] Confirm `firestore.rules` and indexes are deployed to production Firebase (`soundly-prod-515523`).
- [ ] Verify Cloud Functions proxy logs and error rate look healthy prior to App Review.
- [ ] Prepare `web/soundly/index.html` update to swap TestFlight beta CTAs for the live App Store link once approved.

## Deferred to Post-1.0

- [ ] **1.0.1:** Unstash and ship Tabbed Meridian widget enhancements (`git stash list`).
- [ ] **Future (Pro Monetization):** Re-enable `ProAccessRules.isPaywallEnabled = true`, verify Paid Apps Agreement & Small Business Program, submit StoreKit products (`monthly`, `annual`, `emerald`), and test sandbox purchase/renewal/restore/expiry flows.
