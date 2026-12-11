# Soundly Free vs. Pro: Capability Ideas

Brainstorm of features to split between Free and Pro, both existing and new. For the current, committed split see [PRO_TIER_PLAN.md](PRO_TIER_PLAN.md).

## Principle

Keep the core job free: live arrivals, service alerts, and nearby station. Charge for **convenience, personalization, and power features**. Never paywall safety-related information such as alerts.

> **Update:** Watching a train (departure notification) and manual Live Activities / Dynamic Island are now **Free**. Pro value comes from automation (items below), not from the basic countdown.

## 1. Existing Features That Could Be Tiered

| Feature | Free | Pro | Why |
| :--- | :--- | :--- | :--- |
| **Ride Stats** | Totals only (trips, distance) | History, per-station breakdown, monthly/yearly recaps, shareable cards | On-device already; strong retention hook |
| **App icons** | Default | Classic, DualLine, future seasonal icons | Cheap to ship, visible |
| **Widget train styles** | One style | All styles | Pure cosmetics |
| **Themes & accent colors** | System | Custom accents, Light/Dark override | Extends existing Pro item |
| **Feedback** | Bug reports | Priority feature voting | Low cost, makes Pro users feel heard |
| **Cloud sync** | Selected station, 2 routes | Full history and stats backup | Sync already built |

## 2. New Ideas Using Data You Already Collect

1. **Reliability scores** (Gold `station_reliability_hourly` mart already exists)
   - Free: basic "usually on time" badge
   - Pro: "this train is late 70% of the time at 8 AM", best departure time for a route
2. **Smart commute alerts (Pro):** push or Live Activity when your usual train is delayed, or "leave now to catch the 8:12". Schedulable by weekday and time.
3. **Auto-start Live Activities (Pro):** start at commute time or on arrival at a saved station. Manual start is free for everyone.
4. **Arrival history and delay trends (Pro):** charts from Silver/Gold data, "how late was my train last week".
5. **Offline schedule fallback:** uses the existing 36h static GTFS export.
   - Free: live data only
   - Pro: cached schedule when the feed is down or in a tunnel

## 3. Widgets & Live Activities

- **Lock Screen and StandBy widgets (Pro).** Small and Medium Home Screen widgets are already Pro.
- **Multi-station widget (Pro):** several stations or routes in one widget.
- **Interactive widget (Pro):** swap direction with a tap (AppIntents).
- **Widget refresh priority (Pro):** more frequent timeline refreshes. iOS limits this, so keep marketing copy honest.
- **Dynamic Island options (Pro):** compact layouts and custom dismiss delay (already planned).

## 4. Integrations

- **Apple Watch app / complications (Pro):** high perceived value, more work.
- **Siri & Shortcuts (Pro):** "Next train from Roosevelt". Free could allow a single shortcut.
- **Calendar-aware alerts (Pro):** leave-by reminders for events with a Link trip.
- **CarPlay, Focus filters, Share Sheet (Pro):** lower priority.

## 5. Social & Family

- **Share my ETA:** Free a few times per week, Pro unlimited. Spreads the app to non-users.
- **Family Sharing:** make Emerald (lifetime) eligible.
- **Group trips (Pro):** shared saved routes.

## 6. Limits to Tune

| Area | Free | Pro |
| :--- | :--- | :--- |
| Saved routes | 2 | Unlimited |
| Widgets | 1 | Multiple |
| Refresh | 30s | 5s / 10s turbo |
| Alerts | Basic service alerts | Personalized alerts for your routes only |
| Trip planner | Simple A to B | Multi-stop, "arrive by" |

## 7. Free Features That Drive Growth

Keep these free: nearby station, Quick Start, Share my ETA, and manual Live Activities. Consider a **7-day Pro trial of the "wow" features** (Live Activities and widgets).

## 8. Suggested Build Order

1. Delay alerts and auto-start Live Activities (high value for commuters)
2. Reliability insights (uses data you already collect)
3. Ride Stats recaps and shareable cards (cheap, good marketing)
4. Siri & Shortcuts, then Apple Watch

## Open Question

Are you aiming mainly at **daily commuters** or **occasional riders**? Commuters value alerts and reliability. Occasional riders respond more to cosmetics and shareable stats.
