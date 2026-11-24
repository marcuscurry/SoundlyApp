# Soundly — prototyping roadmap

> Audience: Seattle transit riders broadly  
> Platforms: iPhone + widget + iPad + Mac  
> Data scope: Undecided (decided at Phase 4)

---

## Guiding philosophy

Don't let platforms or scope ambiguity touch the code until the core is proven. The current project built views first and discovered too late that App Groups weren't configured, the 2 Line filter returns nothing, and Roosevelt Station is baked in everywhere. This roadmap inverts that order: contracts first, UI second, platforms third, scope last.

---

## Roadmap overview

```mermaid
flowchart TD
    P1["Phase 1 — Foundation\nGeneric data layer, App Group, no Roosevelt bias"]
    P2["Phase 2 — Core iPhone experience\nLocation-first home, stop search, working widget, all filters"]
    P3["Phase 3 — Platform expansion\niPad adaptive layout, Mac Catalyst, macOS widget"]
    P4["Phase 4 — Scope decision point\nLink-only depth vs. Metro bus vs. all Puget Sound"]

    P1 --> P2 --> P3 --> P4

    P4 --> A["Stay Link-only\nDeepen realtime + alerts"]
    P4 --> B["Add Metro bus\nOBA already supports it"]
    P4 --> C["All Puget Sound\nBigger data model rework"]
```

---

## Phase 1 — Foundation

**Goal:** The shared data layer exists and is verified on a real device before any views are written.

| Component | What to build | Why |
|---|---|---|
| `Stop` model | Generic stop type — no hardcoded IDs, no Roosevelt presets | Views built on a biased model propagate that bias everywhere |
| `TransitAPI` | Route-agnostic fetch — all filters wired through, not stubbed | The 2 Line filter silently returns nothing if this isn't done here |
| `SharedStore` | App Group entitlement configured and verified on device first | The current project discovered this gap after views were already written |

**Exit criteria:** A unit test or CLI script can fetch arrivals for any arbitrary stop ID anywhere on the OBA network and filter by any route. App Group is confirmed working between two targets on a physical device.

---

## Phase 2 — Core iPhone experience

**Goal:** A stranger in Beacon Hill can open the app cold and see useful, accurate information without touching any settings.

- **Location-first home screen** — the nearest stop is always visible, not a one-time landing page that disappears after first use
- **Stop search** — powered by OBA's stop search endpoint, no hardcoded presets as the primary path
- **Working widget** — reads the selected stop via App Group, verified on device, not just simulator
- **All filters end-to-end** — 1 Line, 2 Line, and all rail each return correct data
- **Firebase initialized** — `FirebaseApp.configure()` called at launch, basic analytics instrumented from day one so shipped data can inform Phase 4

**Exit criteria:** All of the above verified on a physical device by someone other than the developer, at a stop other than Roosevelt.

---

## Phase 3 — Platform expansion

**Goal:** Widen to iPad and Mac only after the iPhone experience is stable.

Before adding the Mac Catalyst target, audit the shared view layer for iOS-only APIs:

- `Color(.secondarySystemBackground)` and similar UIKit-backed types
- `textInputAutocapitalization` and other iOS-only modifiers not guarded by `#if os(iOS)`
- Any layout that assumes a narrow single-column phone canvas

| Platform | Work required |
|---|---|
| iPad | Adaptive layout — sidebar + detail column split using `NavigationSplitView` |
| Mac Catalyst | New Xcode target, menu bar integration, window sizing constraints |
| macOS widget | Notification Center slot, verify WidgetKit behaves correctly outside iOS |

**Exit criteria:** The app builds and runs without warnings on iPhone, iPad, and Mac. The widget appears correctly in all three environments.

---

## Phase 4 — Scope decision point

Use analytics collected since Phase 2 to decide what riders actually want before committing to a data model expansion.

| Option | Signal to look for | Technical cost |
|---|---|---|
| Stay Link-only | High retention, users satisfied with current stops | Low — deepen realtime, add push alerts for delays |
| Add King County Metro bus | Users searching for stops that return no results | Medium — OBA supports it with the same API; route model needs generalizing |
| All Puget Sound transit | Usage from outside Seattle core, requests for ferry/Sounder | High — significant data model rework, UI needs to handle many more route types |

The OBA API already covers Metro buses with the same stop ID scheme, so expansion is technically low-lift. Whether it's the right move is a product question, not an engineering one — and only shipped data can answer it.
