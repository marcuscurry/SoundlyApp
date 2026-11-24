# Soundly — step-by-step launch walkthrough

> Started: 2026-11-23
> Firebase prod project: `soundly-prod-515523` (Blaze plan; free-trial credit carries over; no organization yet)
> Combines [[soundly-roadmap]] (product phases) and [[production-readiness-breakdown]] (release pipeline) into a single ordered checklist. Architecture deep dive: [[soundly-architecture-analysis]].

Work top to bottom. Each stage ends with a **Done when** check — don't start the next stage until it passes.

---

## Stage 0 — Decisions (½ hour, no code)

- [ ] **Write the one-sentence 1.0 promise.** Recommended: *"Live Link light rail arrivals for your station, on your iPhone and Home Screen."*
- [ ] **1.0 platforms:** iPhone + widget only. iPad/Mac come after launch (roadmap Phase 3).
- [ ] **Line scope:** 1 Line only for now; add the 2 Line in 1.0 only if its station picker and data are verified (Stage 4).
- [ ] **Privacy stance:** no account, no data tied to identity, Firebase Analytics + Crashlytics only.
- [ ] **Ownership:** personal Google and Apple accounts for now; move to Rozar later (see the appendix).

**Done when:** the promise is written at the top of [[soundly-roadmap]].

---

## Stage 1 — Production backend (current stage)

### 1a. Firebase console
- [x] Create the `soundly-prod-515523` project
- [x] Upgrade to Blaze
- [ ] Add Firebase to the Google Cloud project if it isn't on the Firebase home page yet: go to console.firebase.google.com → **Create a project** → **Add Firebase to Google Cloud project**
- [ ] Turn on Google Analytics (Project settings → Integrations → Google Analytics)
- [ ] **\$5 budget alert:** console.cloud.google.com/billing → Budgets & alerts → Create budget
- [ ] Calendar reminder: **trial credits expire ~2027-02-20.** Upgrading carries the project over automatically; just make sure the card on file is valid.

### 1b. Local tools (one-time)
```bash
nvm install 22 && nvm alias default 22      # Firebase CLI needs Node 20+
npm install -g firebase-tools
firebase login
brew install python@3.11                     # firebase.json targets python311
```

### 1c. Secrets and Python environment
```bash
cd "/Users/marcuscurry/Documents/Personal Projects/SeattleTransitTracker"
firebase use prod                            # alias is already in .firebaserc
firebase functions:secrets:set OBA_API_KEY   # paste the key from ../.env

cd functions
python3.11 -m venv soundly_venv
ln -s soundly_venv venv                      # Firebase CLI only looks for functions/venv
source soundly_venv/bin/activate
pip install -r requirements.txt
python -m unittest test_main test_collector  # should report OK
cd ..
```

### 1d. Deploy
```bash
firebase deploy --only functions
```
- The first deploy turns on Cloud Functions, Cloud Build, Artifact Registry, Cloud Scheduler, Secret Manager and Cloud Run. This takes a few minutes.
- If asked for an **Artifact Registry cleanup policy**, accept the default.
- Copy the `get_arrivals` URL it prints, e.g. `https://us-west1-soundly-prod-515523.cloudfunctions.net/get_arrivals`.

### 1e. Verify
- [x] Proxy works:
  `curl "https://us-west1-soundly-prod-515523.cloudfunctions.net/get_arrivals?stopId=40_990003"` returns JSON arrivals (deployed in `us-west1` Oregon)
- [x] Collector runs: `firebase functions:log --only collect-arrivals` shows `collect_arrivals success rows=…` once a minute (note the hyphen — 2nd-gen Cloud Run services convert underscores to hyphens)
- [x] Data lands: in the BigQuery console, run
  ```sql
  SELECT route_name, stop_name, predicted_arrival, schedule_deviation_seconds
  FROM `soundly-prod-515523.soundly_transit.stop_arrivals`
  ORDER BY observed_at DESC LIMIT 50;
  ```
- [x] The table shows **Partition expiration: 90 days** (BigQuery → `arrival_observations` → Details)

### 1f. Monitoring (do the same day)
- [x] Cloud console → Monitoring → Alerting: email alert when `get_arrivals` 5xx count > 5 in 5 min (`Soundly Prod - get_arrivals 5xx errors`)
- [ ] Log-based alert on `collect_arrivals error=` or `collect_arrivals configuration_error`, so you notice gaps in the data

**Done when:** the curl works, rows appear in BigQuery for 24 hours straight, and alerts are set.

---

## Stage 2 — Wire the app to production (roadmap Phase 1 exit)

- [x] Add `TRANSIT_PROXY_BASE_URL` = the `get_arrivals` URL to the Info.plist of **both** the app and the `TransitWidget` target. Release builds read it from Info.plist ([TransitAPI.swift](../Soundly/App/Shared/Services/TransitAPI.swift)).
- [x] Confirm no `OBA_API_KEY` is in any scheme, Info.plist or bundled file for Release (direct-key access is already `#if DEBUG`-only).
- [x] Firebase iOS app: Firebase console → Add app → iOS, bundle ID `net.rozar.soundly` → download `GoogleService-Info.plist` and replace the placeholder.
- [x] Add the Firebase iOS SDK (Swift Package): `FirebaseAnalytics`, `FirebaseCrashlytics`.
- [x] Replace the TODO in `SoundlyApp.swift` with `FirebaseApp.configure()`.
- [x] Add the Crashlytics dSYM upload build phase.
- [x] Log a few analytics events: `station_selected`, `stop_search`, `stop_search_no_results`, `widget_configured`. These answer the Phase 4 scope question later.
- [x] Generic stop model and route-agnostic API: confirm no Roosevelt defaults leak into the views (roadmap Phase 1).

**Done when:** a Release build on your phone shows live arrivals through the proxy, and the event appears in Firebase Analytics → DebugView.

---

## Stage 3 — Apple platform setup

- [ ] Enroll in the Apple Developer Program (\$99/yr, **Individual** for now; Apple can convert it to an Organization once Rozar exists)
- [ ] Register bundle IDs `net.rozar.soundly` and `net.rozar.soundly.TransitWidget`. **Bundle IDs can't change after release.**
- [ ] Register the App Group `group.net.rozar.soundly` and attach it to both IDs
- [ ] Remove the unrelated App Group entry from the widget entitlements
- [ ] Set the minimum iOS version to 17.0, display name, version 1.0 (build 1)
- [ ] Archive Release and install on a physical iPhone

**Done when:** on a signed physical build, picking a station in the app updates the widget.

---

## Stage 4 — Core iPhone experience (roadmap Phase 2 + product hardening)

- [ ] Location-first home: nearest station is always visible, not just on first launch
- [ ] Stop and station search via OneBusAway (scoped to Link)
- [ ] Rename "Favorites" or make it a real saved-stations list
- [ ] Arrivals grouped by direction (northbound / southbound)
- [ ] Friendly states for location denied, offline, no arrivals, API outage and stale data, with "last updated" shown in the app and widget
- [ ] Script that checks every bundled stop ID against live OneBusAway; 2 Line stays only if it passes
- [ ] Accessibility: Dynamic Type, VoiceOver labels, contrast, long station names
- [ ] Tests: `URLProtocol`-mocked `TransitAPI` tests, App Group persistence tests, UI smoke tests

**Done when (roadmap exit):** someone other than you, at a station other than Roosevelt, gets useful arrivals on a physical device with no help.

---

## Stage 5 — Compliance and store assets

- [ ] Update `PRIVACY.md` to cover location (nearby stations only), local storage of saved stations, Firebase Analytics/Crashlytics (not linked to identity), and stop IDs sent to the proxy
- [ ] Publish the privacy policy at a public URL. A free GitHub Pages or Notion page is fine until Rozar has a domain.
- [ ] Support URL (it can be the same page, with a contact email)
- [ ] App Privacy labels in App Store Connect that match the above
- [ ] Update `PrivacyInfo.xcprivacy` for the Firebase SDKs
- [ ] App icon (done in IconComposer), screenshots for 6.9" and 6.1", name, subtitle, description, keywords, category (Navigation or Travel)
- [ ] Review notes: location use, widget, no login, OneBusAway/Sound Transit data source

**Done when:** every item in the Compliance Gate of `RELEASE_CHECKLIST.md` is checked.

---

## Stage 6 — TestFlight

- [ ] Internal TestFlight on your devices: test across restart, reinstall, network loss and station changes
- [ ] External TestFlight with 5–15 Seattle riders, covering different stations and times of day (rush hour, late night, weekend)
- [ ] Watch Crashlytics, proxy error logs and feedback
- [ ] **Bonus:** use the BigQuery arrival data to sanity-check prediction accuracy against what testers report

**Done when:** no known crashes, and testers say the times match what they see on the platform.

---

## Stage 7 — App Store submission

- [ ] Engineering, Product, Compliance and Operations gates in `RELEASE_CHECKLIST.md` all checked
- [ ] Hotfix plan written: the backend can be redeployed in minutes (`firebase deploy --only functions`); for the app, expedited review plus a phased release
- [ ] Submit, and watch the proxy logs during review

---

## Stage 8 — Post-launch and the scope decision (roadmap Phases 3–4)

- [ ] Weekly check: crash-free rate, proxy latency/errors, analytics events, BigQuery collector health
- [ ] Ship 1.x polish: lock screen widgets, service alerts, multiple saved stations
- [ ] **Roadmap Phase 3:** iPad (`NavigationSplitView`), then Mac Catalyst and the macOS widget. Audit iOS-only APIs first.
- [ ] **Roadmap Phase 4 decision**, about 8–12 weeks after launch, using:
  - Analytics: `stop_search_no_results` volume → demand for Metro buses
  - Station selection outside the Link corridor → demand for all of Puget Sound
  - BigQuery: Link reliability by station and time → content for delay alerts and "how late is it usually" features
- [ ] If adding buses: OneBusAway uses the same API; generalize the route model and add routes to `COLLECT_ROUTE_ID` (one collector call per route)

---

## Appendix A — Dev project (whenever convenient)

1. Create `soundly-dev` (Analytics off, Blaze, \$5 budget).
2. `firebase use --add` → select it → alias `dev`.
3. `firebase use dev && firebase functions:secrets:set OBA_API_KEY && firebase deploy --only functions`
4. The collector stays idle in dev automatically: `COLLECT_ENABLED=true` only lives in `functions/.env.prod`.
5. Point Debug builds at the dev `get_arrivals` URL and Release builds at prod (per-configuration Info.plist values or xcconfig files).

## Appendix B — Moving to Rozar later

1. Register Rozar LLC → buy a domain → set up Cloud Identity Free on it (see the walkthrough in chat).
2. Move `soundly-prod-515523` (and dev) into the Rozar organization. The project ID, data and functions stay the same.
3. Create a Rozar billing account and switch the projects to it.
4. Apple: get a D-U-N-S number (allow 1–2 weeks), then ask Apple Support to convert your Individual account to an Organization; the seller name changes to Rozar.
5. Republish the privacy policy and support URL on the Rozar domain, and update App Store Connect.

## Appendix C — Expected monthly cost

| Item | Expected |
|---|---|
| `get_arrivals` (Cloud Functions) | \$0 within free tier at launch scale |
| `collect_arrivals` (~36k runs/mo) | \$0 (free tier) |
| Cloud Scheduler (1 job per project) | \$0 (3 free per billing account) |
| BigQuery storage (~1 GB rolling 90 days) | \$0 (10 GB free) |
| BigQuery streaming inserts | ~\$0.05 |
| Secret Manager | ~\$0–0.06 |
| **Total** | **≈ \$0–1/month**, and covered by trial credit until Feb 2027 |
