# Soundly

Seattle Link transit tracker with iOS widget.

Soundly 1.0 is scoped to Link 1 Line and 2 Line arrivals for iPhone and WidgetKit. Broader bus, ferry, and Mac expansion should wait until the station and widget flow is reliable in TestFlight.

## Structure

- **Soundly/** — Main app (SwiftUI)
- **TransitWidget/** — Widget extension (shared with main app)
- **Shared/** — Models (`Arrival`) and services (`TransitAPI`) used by both targets

## Implemented

The app now includes:

- SwiftUI arrival list with pull-to-refresh
- Saved stop selection with built-in 1 Line and 2 Line stops plus manual stop IDs
- 1 Line, 2 Line, and All Rail filters
- Shared widget timeline provider that reads the same saved stop and filter
- Shared OneBusAway client used by both the app and the widget
- App Group entitlements for app/widget selected-stop sharing
- Friendly empty/error/stale-data states
- Medium widget direction grouping
- Privacy policy draft and 1.0 release checklist

## Runtime Config

To load live data in production, configure the proxy endpoint:

- `TRANSIT_PROXY_BASE_URL` — URL for your proxy endpoint, such as the Firebase `get_arrivals` function

Debug simulator builds also fall back to the repo's local `.env` file for `TRANSIT_PROXY_BASE_URL`, `OBA_API_KEY`, and `ONEBUSAWAY_API_KEY`. Production builds require `TRANSIT_PROXY_BASE_URL`; direct OneBusAway keys are debug-only so end users never receive an API key in the app bundle.

The Firebase client SDK is not initialized in Soundly 1.0. The checked-in placeholder `GoogleService-Info.plist` was removed so a fake Firebase config cannot ship by accident.

For the most reliable local simulator run, open Xcode from the project helper so the app and widget inherit your local `.env` values:

```sh
./scripts/open_xcode_with_env.sh
```

You can also verify the key outside Xcode:

```sh
python3 scripts/fetch_arrivals.py roosevelt-south
```

## Remaining Setup

1. **Apple Developer App Group** — The entitlements are checked in with `group.com.marcuscurry.soundly`; make sure that App Group exists for the selected development team.
2. **Signing** — Choose a development team in Xcode before running on device or simulator with code signing enabled.
3. **Production proxy** — Deploy `functions/get_arrivals` with `OBA_API_KEY` configured outside the app bundle.
4. **Live station validation** — Verify every bundled 1 Line and 2 Line stop ID against live OneBusAway data before external TestFlight.
5. **App Store metadata** — Publish the privacy policy URL, support URL, screenshots, review notes, and privacy labels before submission.

See `PRIVACY.md` and `RELEASE_CHECKLIST.md` for the 1.0 compliance and launch gates.

## Build

Open `Soundly.xcodeproj` in Xcode and build (⌘B).
