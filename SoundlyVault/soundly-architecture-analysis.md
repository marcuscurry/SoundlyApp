****# Soundly — Foundational Architecture & GCP Deep Dive

> Related notes: [[launch-walkthrough]] · [[soundly-roadmap]] · [[production-readiness-breakdown]]

This guide explains how every piece of Soundly works under the hood: how your iPhone app and widget talk to Google Cloud, how Firebase and GCP fit together, why the system is designed this way, its tradeoffs, and how monitoring protects it.

---

## 1. Mental Model: Firebase *is* Google Cloud

A common point of confusion is thinking Firebase and Google Cloud Platform (GCP) are two separate backends. In reality, **`soundly-prod-515523` is a single GCP project**, and Firebase is a developer-friendly layer on top of standard GCP services:

| What you used in Firebase / Code | What actually runs in GCP |
|---|---|
| `@https_fn.on_request` (`get_arrivals`) | **Cloud Run** container service (`get-arrivals` in `us-west1` Oregon) |
| `@scheduler_fn.on_schedule` (`collect_arrivals`) | **Cloud Scheduler** cron job + private **Cloud Run** service (`collect-arrivals`) |
| `SecretParam("OBA_API_KEY")` | **Secret Manager** encrypted secret injected at container startup |
| `firebase deploy --only functions` | **Cloud Build** packages Python 3.11 into a Docker image stored in **Artifact Registry** (auto-deleted after 1 day) |
| `collector.py` (`google-cloud-bigquery`) | **BigQuery** columnar data warehouse (`soundly_transit` dataset) |
| `print(..., flush=True)` | **Cloud Logging** structured log stream |
| `FirebaseAnalytics` & `FirebaseCrashlytics` | **Google Analytics 4 (GA4)** & **Crashlytics** symbolicated crash pipeline |

---

## 2. End-to-End Architecture: Three Independent Planes

Soundly is split into **three independent data paths** so that analytics or data collection can never slow down or break live rider arrivals.

```mermaid
flowchart TB
    subgraph iOS["iPhone & WidgetKit (net.rozar.soundly)"]
        App["Soundly App\n(ContentView / HomeTabView)"]
        Widget["TransitWidget\n(WidgetKit Extension)"]
        AppGroup[("App Group UserDefaults\ngroup.net.rozar.soundly")]
        FBSDK["Firebase iOS SDK\n(Analytics + Crashlytics)"]
        App <--> AppGroup
        Widget --> AppGroup
        App --> FBSDK
    end

    subgraph GCP["GCP Project: soundly-prod-515523"]
        RunProxy["Cloud Run: get-arrivals\n(Public HTTPS + 20s RAM cache)"]
        Sched["Cloud Scheduler\n(* 0-1,4-23 * * * PT)"]
        RunCollect["Cloud Run: collect-arrivals\n(Private OIDC-only)"]
        Secrets["Secret Manager\n(OBA_API_KEY)"]
        BQRaw[("BigQuery Table\narrival_observations\n(90-day partition expiry)")]
        BQView["BigQuery View\nstop_arrivals\n(Latest reading per trip+stop)"]
        Mon["Cloud Monitoring & Logging\n(5xx Metric Alert + Log Alert)"]
        GA["Firebase Analytics (GA4)\n& Crashlytics"]
    end

    subgraph External["Puget Sound Transit Upstream"]
        OBA["OneBusAway REST API\napi.pugetsound.onebusaway.org"]
    end

    App -- "1. HTTPS GET ?stopId=..." --> RunProxy
    Widget -- "1. HTTPS GET ?stopId=..." --> RunProxy
    Secrets -. "Injects env var" .-> RunProxy
    Secrets -. "Injects env var" .-> RunCollect
    RunProxy -- "Cache miss (8s timeout)" --> OBA

    Sched -- "2. Authenticated POST\nevery 1 min" --> RunCollect
    RunCollect -- "Single call: trips-for-route" --> OBA
    RunCollect -- "Streaming JSON insert" --> BQRaw
    BQRaw --> BQView

    FBSDK -- "3. Batched events &\ncrash reports" --> GA
    RunProxy -. "Metrics & stdout" .-> Mon
    RunCollect -. "Logs & errors" .-> Mon
```

---

## 3. How the App Communicates with GCP

### Path A: Live Rider Arrivals (App & Widget → Cloud Run → OneBusAway)

```mermaid
sequenceDiagram
    participant iOS as iPhone / Widget (TransitAPI.swift)
    participant CR as Cloud Run (get-arrivals)
    participant OBA as OneBusAway API

    iOS->>CR: GET /?stopId=40_990003&minutesBefore=0&minutesAfter=60
    Note over CR: OBA_API_KEY already in memory<br/>from Secret Manager
    alt Fresh entry in _CACHE (< 20s old)
        CR-->>iOS: 200 OK (Cached JSON, ~20–50ms)
    else Cache miss or expired
        CR->>OBA: GET arrivals-and-departures-for-stop/40_990003.json?key=...
        OBA-->>CR: Raw OBA JSON
        Note over CR: Store in _CACHE[(stop, before, after)]
        CR-->>iOS: 200 OK + Cache-Control: public, max-age=15
    end
    Note over iOS: Sanitize, filter by line,<br/>cache in App Group, render UI
```

1. **Configuration lookup:** At runtime, `Soundly/App/Shared/Services/TransitAPI.swift` reads `TRANSIT_PROXY_BASE_URL` (`https://us-west1-soundly-prod-515523.cloudfunctions.net/get_arrivals`) from `Soundly/Soundly-Info.plist` (for the app) or `Soundly/TransitWidget-Info.plist` (for the widget).
   - Direct OneBusAway API key fallback is compiled out of Release builds (`#if DEBUG`), so your `OBA_API_KEY` never ships inside the `.ipa` binary.
2. **Station pairs = 2 parallel requests:** Because Link stations have separate northbound and southbound platform IDs (e.g. `40_990004` and `40_990003`), `Soundly/App/ContentView.swift` uses a Swift `ThrowingTaskGroup` to request both platforms simultaneously and merges/sorts the results on `@MainActor`.
3. **Resilience & local caching:**
   - `TransitAPI.swift` uses an `8s` request timeout and retries transient failures once after `250ms`.
   - Successful responses are cached in the shared App Group (`group.net.rozar.soundly`) via `SharedStore.swift`. If the rider goes into a tunnel without cell service, `ContentView` keeps displaying the cached arrivals with a stale-data banner rather than wiping the screen.

---

### Path B: The Historical Transit Collector (Cloud Scheduler → Cloud Run → BigQuery)

Your iPhone app **never** touches BigQuery. This pipeline runs purely cloud-to-cloud:

1. **Trigger:** Cloud Scheduler fires `* 0-1,4-23 * * *` Pacific Time (every minute during Link operating hours, pausing from 2:00–3:59 AM when trains aren't running).
2. **Private IAM auth:** Unlike `get-arrivals` (`invoker="public"`), `collect-arrivals` is **private**. Cloud Scheduler attaches a cryptographic Google OIDC token for your service account; random internet callers get `403 Forbidden`.
3. **Whole-line efficiency:** Instead of polling 50+ stops individually, `functions/collector.py` calls `trips-for-route/40_100479.json?includeStatus=true&includeSchedule=true` **once**. Because 2 Line trains share the Lynnwood–International District track with the 1 Line, OneBusAway returns active trips for *both* lines in that single payload (~25–35 active trains).
4. **Append-only + View deduplication:**
   - Every minute, `collector.py` streams one row per active, real-time predicted train into `arrival_observations` (recording its next stop, scheduled arrival, predicted arrival, `schedule_deviation_seconds`, and GPS lat/lon).
   - `arrival_observations` is **partitioned by `service_date`** with **`partition_expiration_days = 90`** and **clustered by `route_id, stop_id`**. When a partition turns 91 days old, BigQuery drops it automatically for free.
   - The `stop_arrivals` SQL view runs `ROW_NUMBER() OVER (PARTITION BY service_date, trip_id, stop_id ORDER BY observed_at DESC) = 1`, giving you the final prediction right before each train reached each station—without expensive `UPDATE`/`MERGE` queries.

---

### Path C: Client Telemetry (App → Firebase Analytics & Crashlytics)

1. **Why `GoogleService-Info.plist` has an `API_KEY`:** Unlike `OBA_API_KEY` (which grants quota on a third-party API), the `API_KEY` inside `Soundly/App/GoogleService-Info.plist` is a public Firebase project routing identifier required by Google's SDKs. It cannot read your BigQuery data or modify Cloud Functions.
2. **Battery-aware batching:** When `Soundly/App/AppAnalytics.swift` logs `station_selected` or `stop_search_no_results`, Firebase writes the event to local SQLite on the phone and uploads batches periodically (~1 hour in production, or immediately when the app moves to the background) to preserve battery.
3. **Symbolicated crashes:** In Release/Archive builds, Xcode generates `.dSYM` debug symbol files (mapping raw memory addresses back to Swift file names and line numbers) and our `Upload Crashlytics dSYMs` phase uploads them to Firebase so production crash reports are human-readable.

---

## 4. Design Pros, Cons & Tradeoffs

### Proxy (`get-arrivals`) vs. Calling OneBusAway Directly from the iPhone

| Dimension | Pros of Current Proxy Design | Cons / Tradeoffs |
|---|---|---|
| **Security & Key Rotation** | `OBA_API_KEY` lives only in Secret Manager. If compromised or rotated, you update the secret in 5 seconds—no App Store review needed. | You now operate a backend endpoint that is on the critical path for live arrivals. |
| **Agility & Bug Fixing** | If OneBusAway changes its payload or you add GTFS-Realtime later, you can patch `functions/main.py` instantly for existing app versions. | Adds one extra network hop (`Seattle iPhone → us-west1 (Oregon) → Seattle OBA → Oregon → Seattle iPhone`, ~10–15ms extra RTT). |
| **Cold Starts** | Scales to **zero instances ($0)** when nobody is using the app overnight. | First request after ~15 minutes of zero traffic hits a **Cloud Run cold start** (~0.8–1.5s while Python + Flask boot). |
| **Caching** | 20-second `_CACHE` + `Cache-Control: max-age=15` absorbs burst refreshes when multiple users check Westlake at rush hour. | `_CACHE` is an **in-memory Python dict per container**—if Cloud Run autoscales to 3 containers, each has its own 20s cache, and restarts clear it. |

> [!tip]
> **Regional colocation (`us-west1`):** Both `get-arrivals` and `collect-arrivals` are configured in `us-west1` (Oregon) via `options.set_global_options(region=options.SupportedRegion.US_WEST1)`, keeping proxy-to-OneBusAway and proxy-to-Seattle-rider round-trip latency to ~5–15ms.

---

### Public Proxy (`invoker="public"`) Security Tradeoff

- **Why it's public right now:** Soundly intentionally has **no user sign-in**, and WidgetKit extensions need to fetch arrivals in the background with zero auth friction.
- **The risk:** Anyone who inspects network traffic can see `https://get-arrivals-ohx26b52ua-uc.a.run.app` and call it from their own script, potentially exhausting your OneBusAway rate limit or burning Cloud Run invocations.
- **How to harden when traffic grows:** Enable **Firebase App Check** (using Apple's hardware-backed `AppAttest` on iOS) and verify the `X-Firebase-AppCheck` header in `get_arrivals`—that proves requests come from genuine copies of Soundly on real Apple devices without requiring user accounts.

---

### Stateless BigQuery Collector (`arrival_observations` + View) Tradeoffs

- **Pros:**
  - **1,440× fewer API calls** than polling per-stop (~1,200 calls/day vs ~70,000 calls/day).
  - **Zero state to corrupt:** If a run fails at 5:14 PM, 5:15 PM picks right back up.
  - **Rich analytics:** Because you keep every 1-minute observation (not just the final one), you can later analyze *prediction accuracy* (e.g., *"When OBA says a train is 10 minutes away at Capitol Hill, how accurate is that compared to when it actually arrives?"*) as well as actual headways and delays via `stop_arrivals`.
- **Cons / Nuances to know:**
  - **Estimated arrival vs. physical door-open time:** OneBusAway gives real-time predictions (`nextStop` + `scheduleDeviation`), not physical track-circuit timestamps. `stop_arrivals` takes the last observation while `nextStop == X`, which is typically within 15–45 seconds of actual arrival.
  - **2 Line coverage nuance:** Calling `trips-for-route/40_100479` captures 1 Line trains plus 2 Line trains interlined onto the 1 Line corridor. If Sound Transit runs any isolated Eastside-only 2 Line shuttles (e.g., late-night or construction split service) that don't touch the 1 Line corridor, polling `40_2LINE` alongside `40_100479` (deduplicating by `trip_id`) would ensure 100% Eastside coverage.
  - **Streaming insert cost:** BigQuery's legacy streaming API (`insert_rows_json`) isn't part of the free tier, though at ~18–20 MB/day (~0.6 GB/month) it costs roughly **$0.03–$0.05/month**.

---

## 5. How Monitoring Works (and Its One Blind Spot)

Your observability stack has **four layers**, each catching a different class of failure:

```mermaid
flowchart LR
    A["1. Metric Alert\nCloud Run 5xx > 5 in 5m"] --> Email["Email Notification"]
    B["2. Log-Based Alert\ncollect-arrivals error logs"] --> Email
    C["3. Billing Budget\n$5/mo @ 50%, 90%, 100%"] --> Email
    D["4. Crashlytics\niOS fatal crashes"] --> Email
```

1. **Rider-path availability (`Soundly Prod - get_arrivals 5xx errors`):**
   - Queries GCP's time-series database every minute for `run.googleapis.com/request_count` on `get-arrivals` filtered to `response_code_class = 5xx`.
   - Uses `ALIGN_SUM` (sum within each 5-minute window per revision) + `REDUCE_SUM` (sum across all active Cloud Run revisions). If total 5xx responses exceed **5** in 5 minutes (e.g., OneBusAway is down returning `502`, or `OBA_API_KEY` broke returning `503`), it opens an incident and emails you.
2. **Data-pipeline health (`Soundly Prod - collect_arrivals errors`):**
   - Watches Cloud Logging in real time for `"collect_arrivals error="` or `"collect_arrivals configuration_error"` on `collect-arrivals`, throttled to **1 email per hour** so an upstream OneBusAway outage doesn't flood your inbox every 60 seconds.
3. **Cost safety net ($5 Billing Budget):**
   - Tracks gross GCP usage (even while covered by your $300 trial credit) and emails you at $2.50, $4.50, and $5.00.
   - **Important:** GCP budget alerts **do not automatically shut off services**—they only alert you so you can intervene. (To cap runaway compute, you can also set `max_instances=5` on `@https_fn.on_request` in `main.py`.)
4. **Silent-failure blind spot to keep in mind:**
   - Log-based alerts trigger when an error *is logged*. If Cloud Scheduler itself were ever paused in the console, `collect-arrivals` would simply never run and log nothing. If you ever want to close that gap, Cloud Monitoring supports a **"Metric absence"** alert on `collect-arrivals` request count (e.g., alert if 0 runs occur for 3 hours during daytime).

---

## 6. Cost Anatomy at Launch vs. Growth

| Service | Current Launch Scale (~1–50 users) | At ~1,000 Daily Riders |
|---|---|---|
| **Cloud Run (`get-arrivals`)** | $0 (2M free requests/mo) | Still within 2M free tier (especially with 20s cache) |
| **Cloud Run (`collect-arrivals`)** | $0 (~36k runs/mo) | $0 (fixed — doesn't scale with user count!) |
| **Cloud Scheduler** | $0 (3 free jobs/account) | $0 |
| **BigQuery Storage (90-day rolling)** | $0 (~1 GB vs 10 GB free) | $0 (fixed — doesn't scale with user count!) |
| **BigQuery Streaming Inserts** | ~$0.05/mo | ~$0.05/mo (fixed!) |
| **Secret Manager & Artifact Registry** | ~$0–$0.06/mo (1-day image cleanup) | ~$0–$0.06/mo |
| **Firebase Analytics & Crashlytics** | $0 (unlimited free) | $0 (unlimited free) |

Notice the key architectural property of this split: **your BigQuery data collection cost is completely independent of how many users download Soundly**, because riders never trigger collector runs or BigQuery writes.
