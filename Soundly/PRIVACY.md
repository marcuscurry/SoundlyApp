# Soundly Privacy Policy

Last updated: December 8, 2026

Soundly is a Seattle-area Link light rail transit app backed by Google Cloud / Firebase.

## Account & Synced Data

- Soundly supports Sign in with Apple, Google Sign-In, and Email/Password authentication powered by Firebase Authentication.
- Your selected station, saved routes, display name, app preferences, and optional profile photo (`users/{uid}/media/avatar`) are stored in Google Cloud Firestore under your authenticated user ID so they stay in sync across devices, and cached locally under your user ID on device.
- You can permanently delete your account, synced Cloud Firestore data, and that account's local Ride Stats at any time from **Settings → Account & Cloud Sync → Delete Account**.

## Location & Live Arrivals

- Location permission is optional and is used strictly on device to find the closest Link station and, if you explicitly enable **Ride Stats**, to count Link trips, rail distance covered, and station visits/boards/deboards.
- Recorded Ride Stats and trip logs are stored exclusively on your device and are never uploaded to Soundly servers or Cloud Firestore. You can pause tracking or reset all Ride Stats at any time from **Account → Stats**.
- Live arrival requests send selected OneBusAway stop IDs to the Soundly transit proxy.
- Soundly does not send precise device coordinates to the transit proxy.
- Soundly does not use third-party advertising or cross-app tracking.

## Analytics, Crash Reporting & Optional Feedback

- Soundly uses Firebase Analytics and Firebase Crashlytics for aggregate reliability and product diagnostics without cross-app tracking.
- If you submit an in-app bug report, feature idea, or watched-train arrival accuracy rating, your feedback and optional privacy-safe app diagnostics (app version, iOS version, active station/line filter, and transit feed status—never GPS coordinates or Ride Stats logs) are stored in Cloud Firestore under your user ID to improve service reliability.

## Contact

Use the App Store support URL for privacy questions or data requests.
