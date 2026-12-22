# Soundly Privacy Policy

Last updated: December 21, 2026

Soundly is a Seattle-area Link light rail transit app for iPhone backed by Google Cloud / Firebase. Soundly does not sell personal data, display third-party advertising, or track you across apps or websites.

## Guest Mode & Optional Account Sync

- **No account required:** You can use Soundly in **Guest Mode** without creating an account. Your selected Link station, saved routes, Commute Alerts, preferences, and optional Ride Stats remain stored locally on your iPhone (shared only with the Soundly Home Screen widget via an on-device App Group container).
- **Optional Cloud Sync:** If you choose to sign in with **Sign in with Apple**, **Google Sign-In**, or **Email & Password** (powered by Firebase Authentication), Soundly stores your selected station, saved routes, display name, email address (when provided by your sign-in method), app preferences, and optional profile photo (`users/{uid}/media/avatar`) in Google Cloud Firestore under your authenticated user ID (`uid`) so they stay in sync across devices.
- **Account deletion:** Signed-in riders can permanently delete their Soundly account, synced Cloud Firestore profile and avatar, and that account's on-device Ride Stats at any time from **Account → Delete Account**. Guest riders can clear all local guest data from **Account → Clear Guest Data**.

## On-Device Location & Ride Stats

- Location permission is optional and is processed **strictly on your iPhone** to find the closest Link light rail station and, if you explicitly turn on **Ride Stats**, to count Link trips, rail distance covered, and station visits, boards, and deboards using low-power station geofences.
- Precise device GPS coordinates and recorded Ride Stats trip logs are **never** uploaded to Soundly servers or Cloud Firestore. You can pause tracking or reset all Ride Stats at any time from **Account → Stats**.

## Live Arrivals, Empirical ETAs & Commute Alerts

- Live arrival requests (from the app, Home Screen widgets, Live Activities, and background Commute Alert delay checks) send only OneBusAway stop IDs to the Soundly transit proxy (`us-west1`). They do not include your precise GPS coordinates or account identity.
- Recurring "Leave now" Commute Alert reminders are scheduled locally on your device using iOS local notifications.

## Analytics, Crash Reporting & Optional Feedback

- Soundly uses **Firebase Analytics** (unlinked product interaction events such as station selection, stop search counts, widget configuration, and IP-derived coarse region) and **Firebase Crashlytics** (crash traces and transit feed error breadcrumbs) to maintain reliability without cross-app tracking.
- If you submit an in-app bug report, feature idea, or watched-train arrival accuracy rating while signed in, your feedback and optional privacy-safe app diagnostics (app version, build number, iOS version, device model, Soundly Pro tier state, selected station name, active line filter, and transit feed health—never GPS coordinates or Ride Stats logs) are stored in Cloud Firestore under your user ID so we can diagnose and fix issues.

## Soundly Pro Purchases

- Soundly Pro subscriptions and lifetime unlocks are processed directly by Apple through StoreKit. Soundly never receives or stores your payment card or billing details.

## Contact

For privacy questions, support, or data deletion requests, email **support@rozar.net** or visit the App Store support URL.
