# Soundly production-readiness breakdown

This breakdown is based on the current MVP: a SwiftUI iPhone app with tab navigation, saved station selection, nearest 1 Line preview, live OneBusAway arrivals, shared App Group storage, and a WidgetKit extension.

## Current MVP snapshot

### What is working

- Main app shows upcoming arrivals for a selected Link station.
- Station picker includes hardcoded 1 Line station pairs with northbound and southbound stop IDs.
- Location flow can find the nearest 1 Line station and preview next arrivals in both directions.
- Widget reads the same selected station from App Group storage.
- App and widget share `Arrival`, `TransitMethod`, `TransitStation`, `SharedStore`, and `TransitAPI`.
- API layer supports either a proxy endpoint or direct OneBusAway key for local development.
- Basic unit coverage exists for arrival time selection, route filtering, dotenv parsing, nearest station selection, and paired stop behavior.

### MVP posture

Soundly is a strong prototype, but not yet production ready. The main gap is not basic functionality. The gap is operational confidence: validated signing, production backend configuration, real-device widget behavior, app privacy/compliance, monitoring, broader data correctness, and a rider-ready UX for edge cases.

## Top production concerns

### 1. Production configuration is incomplete

The app currently depends on `TRANSIT_PROXY_BASE_URL` or a direct OneBusAway key. Production should use the proxy path only, so the app never ships with a transit API key.

Concerns:

- `GoogleService-Info.plist` is still a placeholder.
- Firebase is referenced in docs and backend files, but the app launch file still has a TODO for Firebase initialization.
- The Firebase function returns raw upstream responses but has no caching, rate limiting, structured logs, client version handling, or production error envelope.
- The proxy currently does not pass `minutesBefore` or `minutesAfter`, while the direct app call does.

Production improvements:

- Configure real Firebase project files per environment.
- Initialize Firebase at app launch if analytics, crash reporting, remote config, or functions are used.
- Store OneBusAway credentials as Firebase secrets, not plain environment variables.
- Add a stable proxy response contract, even when upstream OneBusAway fails.
- Add short cache windows per stop ID, such as 15-30 seconds, to reduce duplicate widget/app traffic.
- Add backend monitoring for latency, upstream failures, and quota pressure.

### 2. Signing, App Groups, and entitlements need audit

The project has App Group entitlements for app/widget sharing, but these need Apple Developer Portal confirmation.

Concerns:

- App Group must exist under the exact team and bundle IDs.
- Widget entitlement includes an unrelated extra App Group entry that should be removed before production.
- Bundle IDs and display names need finalization.
- Deployment target appears very high, which may unnecessarily exclude most users depending on the current Xcode/iOS setup.

Production improvements:

- Confirm final bundle IDs:
  - App: `com.macurry.Soundly` or final reverse-DNS ID.
  - Widget: app bundle ID plus `.TransitWidget`.
- Register App Group in Apple Developer Portal.
- Ensure both app and widget use only the Soundly App Group.
- Decide minimum iOS version intentionally.
- Verify archive, export, install, and widget data sharing on physical devices.

### 3. Data model is still Link-first and hardcoded

The app currently centers on 1 Line station pairs. That is enough for an MVP, but it limits correctness and product scope.

Concerns:

- 2 Line is present as a filter, but the station picker is only built around 1 Line stations.
- Custom stop IDs exist, but they require riders to know stop IDs.
- Station data is static in code, so service changes require app updates.
- Federal Way extension stations are included; every stop ID must be verified against live OneBusAway production data.
- `All Rail` is implemented as supported rail route names, not a broader transit mode model.

Production improvements:

- Decide the initial public promise: "1 Line only", "Link light rail", or "Puget Sound transit."
- If staying Link-only, remove or hide unsupported surfaces until fully verified.
- If supporting 2 Line, add 2 Line station discovery and real stop-pair mapping.
- Add stop search powered by OneBusAway APIs.
- Move station metadata to a versioned local JSON file or backend-delivered dataset.
- Add an automated validation script that checks every bundled stop ID against live OBA.

### 4. Widget behavior needs real-world hardening

The widget has a clear MVP: selected stop, next arrivals, refresh timeline. It needs production validation.

Concerns:

- Widget refresh policy is simple and may not match actual WidgetKit scheduling behavior.
- Error messages may expose backend or configuration details if not normalized.
- Widget currently supports small and medium only.
- There is no widget-specific snapshot testing.
- App Group sharing must be verified on a signed physical build.

Production improvements:

- Test widget after app selection changes, app reinstall, phone restart, and network failure.
- Add friendly states for no selection, no arrivals, stale data, and service unavailable.
- Consider showing last successful fetch time in the widget.
- Add medium layout with direction-separated rows.
- Add accessory/lock-screen widgets only after the main widget is solid.
- Add widget previews/tests for long station names, empty states, and large text.

### 5. UX needs to move from prototype to rider trust

The current UI is useful, but public riders will need stronger clarity and failure handling.

Concerns:

- The landing page disappears once a stop is selected, but nearby station information remains embedded in arrival lists.
- Favorites currently means one selected station, not a true favorites list.
- Custom Stop ID is developer-friendly, not rider-friendly.
- Pull-to-refresh exists, but automatic refresh cadence in-app is not obvious.
- There is no onboarding explanation for location permission beyond the system prompt.

Production improvements:

- Rename "Favorites" unless multiple favorites are supported.
- Add a real saved-stations list with edit/reorder/delete.
- Add stop/station search as the primary path.
- Keep nearest-station view available even after a saved station exists.
- Show direction grouping for station pairs: northbound and southbound.
- Display stale data clearly when a fetch fails after previous data existed.
- Add empty/error states that tell riders what they can do next.
- Add Dynamic Type, VoiceOver labels, reduced motion, contrast, and localization checks.

### 6. Privacy and App Store compliance are not done yet

Location access and network transit data are normal for this app, but App Review expects clear declarations.

Concerns:

- Location permission exists and has a usage string, but the full privacy story is not documented.
- If Firebase Analytics or Crashlytics is added, App Privacy labels and consent posture must be updated.
- No privacy policy file or URL is visible in the repo.
- If the app stores selected locations, even locally, that should be explained plainly.

Production improvements:

- Create privacy policy URL before TestFlight external testing.
- Document:
  - Location is used to find nearby stations.
  - Saved station preferences are stored locally/App Group.
  - Transit API requests include selected stop IDs.
  - Analytics/crash data, if used, and whether it is linked to identity.
- Complete App Store privacy nutrition labels.
- Ensure no API keys or secrets are embedded in release builds.
- Add `PrivacyInfo.xcprivacy` if required by the SDKs used.

### 7. Test coverage is too thin for App Store confidence

Current tests are a good start, but mostly cover pure model behavior.

Concerns:

- UI tests are still template-level.
- No mocked API tests for success, empty, malformed, and failure responses.
- No persistence/App Group tests.
- No widget rendering tests.
- No integration test for the Firebase proxy contract.

Production improvements:

- Add `URLProtocol`-based API tests for `TransitAPI`.
- Add tests for route-name normalization and unknown route behavior.
- Add tests for selected station persistence and migration.
- Add UI tests for first launch, station selection, refresh, and location-denied state.
- Add backend tests for missing stop ID, missing API key, upstream failure, and successful proxy response.
- Add a release smoke-test checklist for physical devices.

## Recommended product improvements

### Must-have for 1.0

- Production proxy configured and verified.
- Real App Group, signing, bundle IDs, and clean entitlements.
- Real Firebase config or remove Firebase until needed.
- One selected station flow polished end-to-end.
- Verified live arrivals for every bundled 1 Line station.
- Widget works on physical devices after selecting a station.
- Friendly offline/error/stale-data states.
- Privacy policy and App Store privacy labels complete.
- Screenshots, app icon, support URL, marketing copy, and review notes ready.

### Strongly recommended for 1.0

- Real station search, even if scoped to Link stations.
- Multiple saved stations instead of one favorite.
- Direction-grouped arrival list.
- Last updated and stale indicator in both app and widget.
- Backend caching and structured logging.
- Crash reporting.
- Basic analytics for feature usage, with a privacy-conscious setup.
- Accessibility pass for Dynamic Type and VoiceOver.

### Good 1.x improvements

- Live Activity for a selected trip or frequent station.
- Lock Screen widgets.
- Service alerts and disruptions.
- Push notifications for major disruptions or favorite-station delays.
- iPad adaptive layout.
- Mac Catalyst only after the iPhone/widget experience is stable.
- Config-driven station database.
- Broader support for 2 Line, buses, Sounder, ferries, or "all Puget Sound" based on usage signals.

## Production pipeline

### Phase 0: Scope and release definition

Goal: Decide what 1.0 promises.

Decisions:

- Public scope: 1 Line only, Link light rail, or broader transit.
- Platforms: iPhone + widget for 1.0; defer iPad/Mac unless truly needed.
- Data source: Firebase proxy over OneBusAway.
- Privacy posture: no account, no identity-linked data, minimal analytics if any.

Exit criteria:

- One-sentence App Store promise is finalized.
- Unsupported filters/features are removed, hidden, or completed.
- Release checklist is written and owned.

### Phase 1: Production infrastructure

Goal: Make the live-data path reliable and secure.

Work:

- Create production Firebase project.
- Replace placeholder Firebase config.
- Initialize Firebase only if actively used.
- Deploy `get_arrivals` with secret-managed OBA key.
- Add cache, timeout handling, and normalized errors.
- Add structured logging and alerting.
- Add a basic backend test suite.

Exit criteria:

- App and widget can fetch via production proxy.
- Direct OBA key is not present in release app configuration.
- Backend failure modes produce app-safe messages.

### Phase 2: Apple platform setup

Goal: Make the app installable, signable, and widget-capable in release form.

Work:

- Confirm Apple Developer team.
- Register bundle IDs.
- Register App Group.
- Remove unrelated entitlement entries.
- Set final display names and version/build numbers.
- Decide minimum supported iOS version.
- Archive and install release-signed builds on physical devices.

Exit criteria:

- Release archive succeeds.
- App Group sharing works between app and widget on a physical device.
- Widget appears and updates after station selection.

### Phase 3: Product hardening

Goal: Make the app trustworthy for normal riders.

Work:

- Validate every station and stop ID.
- Add station search or make the fixed station list feel intentional.
- Add clear error, empty, offline, and stale states.
- Improve Favorites into real saved stations or rename it.
- Group arrivals by direction.
- Add accessibility pass.
- Add App Store-ready onboarding around location.

Exit criteria:

- First-time user can get useful arrivals without developer knowledge.
- Location denied, no network, no arrivals, and API outage states are all graceful.
- Long station names and large text do not break UI.

### Phase 4: TestFlight

Goal: Find real-device and real-rider issues before App Review.

Work:

- Internal TestFlight with developer devices first.
- External TestFlight with a small Seattle-area group.
- Test at multiple stations and times of day.
- Collect crashes, backend errors, and feedback.
- Run widget-specific tests across phone restart, reinstall, network failure, and station changes.

Exit criteria:

- No known crashers.
- Live data is consistently accurate enough for rider trust.
- Widget behavior is predictable.
- Privacy policy and App Store metadata are final.

### Phase 5: App Store submission

Goal: Submit a clean, reviewable app.

Work:

- Prepare screenshots for required device sizes.
- Finalize app name, subtitle, description, keywords, category, support URL, marketing URL, and privacy URL.
- Complete App Privacy labels.
- Add review notes explaining:
  - Location use.
  - Widget behavior.
  - No login required.
  - Transit data source.
- Submit with production backend enabled.

Exit criteria:

- App Review submission is complete.
- Production backend is monitored during review.
- A rollback/hotfix plan exists for backend or app issues.

### Phase 6: Post-launch operations

Goal: Keep the app reliable after real users arrive.

Work:

- Monitor crash-free sessions, proxy latency, OBA failures, and widget fetch volume.
- Track station-selection patterns and failed searches.
- Maintain station dataset as transit service changes.
- Keep App Store screenshots current.
- Plan 1.1 around observed usage, not assumptions.

Exit criteria:

- There is a weekly launch-monitoring rhythm.
- Bugs and service changes have a clear triage path.
- Product scope decisions are backed by actual usage.

## Suggested release gates

### Engineering gate

- App builds in Release.
- Widget builds in Release.
- No secrets in app bundle.
- Backend proxy deployed with secrets.
- Unit tests pass.
- UI smoke tests pass.
- Physical-device smoke test passes.

### Product gate

- New user can select or find a station.
- Nearby station flow works or degrades gracefully.
- Arrival data is understandable.
- Widget setup is clear.
- All visible filters return meaningful data.

### Compliance gate

- Privacy policy is published.
- App Privacy labels match implementation.
- Location usage string is accurate.
- Support URL works.
- App Review notes are ready.

### Operational gate

- Backend logs are visible.
- Errors trigger alerts.
- Crash reporting is enabled or an alternate crash-monitoring plan exists.
- There is a known hotfix process.

## Biggest risks to resolve first

1. App Group and widget behavior on real signed devices.
2. Production proxy and secret handling.
3. Whether 2 Line/all-rail surfaces are real enough to show in 1.0.
4. Placeholder Firebase configuration.
5. Unrelated widget entitlement entry.
6. Lack of privacy policy and App Privacy labels.
7. Static station data drifting from live transit reality.
8. UI language around "Favorites" implying more functionality than exists.

## Recommended 1.0 target

Ship Soundly 1.0 as a focused iPhone + widget app for Link arrivals, with 1 Line fully verified and 2 Line included only if station selection and data correctness are complete. Keep the first release narrow, reliable, and honest. Use TestFlight data to decide whether 1.1 expands to all Link, Metro buses, or deeper alerting for saved stations.
