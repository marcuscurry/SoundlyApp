# Soundly

Seattle Link transit tracker with iOS widget.

## Structure

- **Soundly/** — Main app (SwiftUI)
- **TransitWidget/** — Widget extension (shared with main app)
- **Shared/** — Models (`Arrival`) and services (`TransitAPI`) used by both targets

## Next Steps

1. **App Groups** — Add the same App Group capability to both Soundly and TransitWidget targets (Signing & Capabilities).
2. **Firebase** — Download `GoogleService-Info.plist` from Firebase Console and replace the placeholder in `Soundly/`.
3. **Implement** — Follow the TODOs in each file to build the transit tracker.

## Build

Open `Soundly.xcodeproj` in Xcode and build (⌘B).
