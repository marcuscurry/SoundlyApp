# Apple Developer Enrollment, Soundly Setup & Rozar LLC Conversion Walkthrough

This walkthrough covers the complete end-to-end Apple platform lifecycle for **Soundly** and **Soundly Pro**:
1. Enrolling today as an **Individual** on your personal Apple ID (fastest approval, zero anti-fraud friction).
2. Registering Soundly's Bundle IDs, App Group, **Sign in with Apple**, and **StoreKit 2** products.
3. Signing **Paid Apps** + enrolling in the **15% App Store Small Business Program**.
4. Running signed `Debug` and `Release` builds on your physical iPhone.
5. Converting the **same** account in-place to **Rozar LLC** later—preserving your Team ID, Sign in with Apple user tokens, App Group data, reviews, and subscriptions—then transferring ownership to a dedicated `@rozar.net` Apple ID.

---

## Why Start on Your Personal Apple ID Today?

| Question | Reality on Apple's Platform |
| :--- | :--- |
| **Should I create a new `@rozar.net` Apple ID today?** | **No.** Brand-new Apple IDs with no iCloud/device trust history frequently trigger anti-fraud holds during Individual enrollment (*"Your enrollment could not be completed"*), stalling approval for days. |
| **Will an `@rozar.net` email make the App Store say "Rozar"?** | **No.** Individual accounts always display your **legal government ID name** (`Marcus Curry`) as the App Store Seller regardless of email address. Meanwhile, customers **never** see your Apple ID email—you can set `support@rozar.net` as your public App Store support address from Day 1. |
| **What happens when I form Rozar LLC?** | Apple Support converts your existing Individual account to an **Organization (`Rozar LLC`)** in place for **free** (no second $99 fee). |
| **Why is in-place conversion critical for Soundly?** | Converting in place keeps your **exact same 10-character Apple `Team ID`**. Transferring an app between two *separate* developer accounts changes the Team ID, which breaks App Groups and requires a complex **Sign in with Apple** user-token migration. In-place conversion requires **zero code or user migration**. |
| **Can I remove my personal Apple ID later?** | **Yes.** Once converted to an Organization, you invite `admin@rozar.net` to the team and transfer the **Account Holder** role to it in 2 minutes. |

---

## Phase 1 — Enroll in the Apple Developer Program ($99/yr)

Enrolling through the **Apple Developer iOS app** uses Face ID + Apple Pay and typically activates in **10–30 minutes** (compared to 24–48 hours on the web).

### 1.1 Pre-Enrollment Check (2 min)
- [x] On your iPhone, open **Settings → [Your Name] → Sign-In & Security** and confirm **Two-Factor Authentication** is **On**.
- [x] Confirm your Apple Account's **First and Last Name** under **Personal Information** exactly match your **government-issued photo ID** (no nicknames or initials).
- [x] Confirm you have a valid payment card in **Apple Wallet** (Apple Pay) and a valid billing street address.

### 1.2 Enroll on iPhone
- [x] Download **[Apple Developer](https://apps.apple.com/us/app/apple-developer/id640199958)** from the iOS App Store.
- [x] Open **Apple Developer** → **Account** tab → sign in with your personal Apple Account.
- [x] Tap **Enroll Now** → review program details → tap **Continue**.
- [x] Confirm your personal legal name, phone number, and address.
- [x] When prompted for **Entity Type**, select **Individual / Sole Proprietor**.
- [x] Complete the government photo ID + selfie check if prompted.
- [x] Agree to the Apple Developer Program License Agreement and pay **$99/year** via Apple Pay (enable auto-renew for now; billing transfers cleanly later).
- [x] Wait for the **"Welcome to the Apple Developer Program"** confirmation email.
- [x] Sign into [developer.apple.com/account](https://developer.apple.com/account) once on your Mac and accept any banner agreements at the top of the dashboard.

**Done when:** [developer.apple.com/account](https://developer.apple.com/account) shows **Membership Details → Program Type: Individual** (and lists a new **Team ID** distinct from your old Personal Team).

---

## Phase 2 — Register Identifiers, Capabilities & Firebase Auth

Open **[Certificates, Identifiers & Profiles → Identifiers](https://developer.apple.com/account/resources/identifiers/list)**.

> **Important:** Bundle IDs are permanent once an app version is uploaded to App Store Connect. Double-check capitalization (`TransitWidget` uses capital `T` and `W`).

### 2.1 Register the Shared App Group
- [x] Click **+** next to *Identifiers* → select **App Groups** → **Continue**.
- [x] **Description:** `Soundly Shared Container`
- [x] **Identifier:** `group.net.rozar.soundly`
- [x] Click **Continue** → **Register**.

### 2.2 Register the Main App Bundle ID (`net.rozar.soundly`)
- [x] Click **+** → **App IDs** → select **App** → **Continue**.
- [x] **Description:** `Soundly`
- [x] **Bundle ID:** Select **Explicit** and enter `net.rozar.soundly`
- [x] Scroll through **Capabilities** and check:
  - [x] **App Groups**
  - [x] **Sign in with Apple** *(leave set to "Enable as a primary App ID")*
  - *(Note: **In-App Purchase** is automatically checked on explicit App IDs.)*
- [x] Click **Continue** → **Register**.
- [x] Click back into **`Soundly` (`net.rozar.soundly`)** in your Identifiers list → scroll to **App Groups** → click **Configure** → check **`group.net.rozar.soundly`** → **Continue** → **Save** → **Confirm**.

### 2.3 Register the Widget Extension Bundle ID (`net.rozar.soundly.TransitWidget`)
- [x] Click **+** → **App IDs** → select **App** → **Continue**.
- [x] **Description:** `Soundly Transit Widget`
- [x] **Bundle ID:** Select **Explicit** and enter `net.rozar.soundly.TransitWidget`
- [x] Under **Capabilities**, check **App Groups** → **Continue** → **Register**.
- [x] Click back into **`Soundly Transit Widget`** → **App Groups** → **Configure** → check **`group.net.rozar.soundly`** → **Continue** → **Save** → **Confirm**.

### 2.4 Enable Sign in with Apple in Firebase
Native iOS apps do **not** require an Apple Web Services ID or `.p8` Auth Key just to sign users in on iPhone:
- [x] Open **[Firebase Console](https://console.firebase.google.com)** → `soundly-prod-515523` → **Authentication → Sign-in method**.
- [x] Click **Add new provider** → **Apple** → toggle **Enable** → **Save** (leave *Services ID / OAuth code flow configuration* blank unless you later add web sign-in).

**Done when:** `group.net.rozar.soundly`, `net.rozar.soundly`, and `net.rozar.soundly.TransitWidget` all appear under [Identifiers](https://developer.apple.com/account/resources/identifiers/list), with `group.net.rozar.soundly` attached to both App IDs.

---

## Phase 3 — Xcode Signing & Physical iPhone Verification

### 3.1 Switch Xcode from Personal Team to Your Paid Team
- [x] Quit Xcode completely (`⌘Q`) and reopen `Soundly/Soundly.xcodeproj`.
- [x] Open **Xcode → Settings… (`⌘,`) → Accounts** → select your Apple ID. You should now see two teams:
  - `Marcus Curry (Personal Team)` *(old free profile)*
  - `Marcus Curry` *(new paid Apple Developer Program team)*
- [x] In the Project Navigator, select the **Soundly** project → **Signing & Capabilities** tab:
  - [x] **`Soundly` target:** Keep **Automatically manage signing** checked → set **Team** to **`Marcus Curry`** (the one **without** *Personal Team*). Confirm Xcode shows zero red errors under *App Groups* and *Sign in with Apple*.
  - [x] **`TransitWidget` target:** Keep **Automatically manage signing** checked → set **Team** to **`Marcus Curry`**. Confirm zero red errors under *App Groups*.

### 3.2 Enable Developer Mode on Your iPhone (One-Time)
- [x] Plug your iPhone into your Mac with a USB-C / Lightning cable and tap **Trust** on the iPhone prompt.
- [x] On your iPhone, go to **Settings → Privacy & Security → Developer Mode** → toggle **ON** → tap **Restart**.
- [x] After the iPhone reboots, unlock it and tap **Turn On** + enter your passcode on the Developer Mode confirmation alert.

### 3.3 Run Both Debug & Release Checks on Your Physical iPhone
- [x] Select your physical iPhone in Xcode's run destination bar and press **Run (`⌘R`)**.
- [x] Sign in (including testing **Sign in with Apple**), grant location permission, and select a Link station.
- [x] Long-press your iPhone Home Screen → **Edit → Add Widget** → add **Soundly** → confirm your chosen station and live arrivals load.
- [x] Change stations inside the Soundly app and return to the Home Screen → confirm the widget updates via `group.net.rozar.soundly`.
- [x] **Archive check (Stage 3 exit gate):** In Xcode, select **Any iOS Device (arm64)** as destination → **Product → Archive** → confirm the Release archive succeeds cleanly without signing or `#if DEBUG` errors.

**Done when:** Picking a station in Soundly on your physical iPhone updates the Home Screen widget, and `Product → Archive` completes cleanly.

---

## Phase 4 — App Store Connect, 15% Small Business Rate & Soundly Pro Setup

Do these right after enrollment if you are wiring up **Soundly Pro** (`PRO_TIER_PLAN.md`), since Apple tax/banking verification takes ~24 hours before Sandbox App Store Connect products resolve on device.

### 4.1 Create the App Record in App Store Connect
- [x] Go to **[App Store Connect](https://appstoreconnect.apple.com)** → **Apps** → click **+** → **New App**.
- [x] **Platforms:** Check **iOS**
- [x] **Name:** `Soundly Transit` *(Home Screen icon still says `Soundly` via `CFBundleDisplayName`)*
- [x] **Primary Language:** English (U.S.)
- [x] **Bundle ID:** `Soundly - net.rozar.soundly`
- [x] **SKU:** `soundly-ios` *(internal-only identifier)*
- [x] **User Access:** Full Access → **Create**.

### 4.2 Sign the Paid Apps Agreement & Claim the 15% Commission Rate
- [x] In App Store Connect, go to **Business** → click **Paid Apps** → accept the **Paid Apps Agreement**.
- [ ] Complete **Tax Forms** (U.S. W-9 using your personal name + SSN while on Individual), **Banking** (personal checking account for now), and **Contacts** (`support@rozar.net` or personal email). Wait for status to turn **Active**.
  - [x] U.S. tax form (W-9) submitted
  - [ ] Banking + Contacts entered, and agreement status shows **Active**
- [x] **Enroll in the 15% commission tier:** Go to **[developer.apple.com/programs/small-business-program](https://developer.apple.com/programs/small-business-program)** → click **Enroll**. Every developer under $1M/yr net revenue qualifies for **15% Apple commission instead of 30%** on both Year-1 subscriptions and Lifetime unlocks—don't leave 15% margin on the table! — *application submitted 2026-12-06; Apple approval pending (watch for the confirmation email)*

### 4.3 Configure Soundly Pro StoreKit Products (per `PRO_TIER_PLAN.md`)
Inside App Store Connect → **Apps → Soundly → Monetization**:
- [x] **Subscriptions** → Create Subscription Group **`Soundly Pro`**:
  - [ ] **Group Display Name & Description** (required): on the `Soundly Pro` group page → **Display Name and Description → Create** → English (U.S.), Display Name `Soundly Pro`, App Name Display `Use App Name`.
  - [x] Subscription **Display Name + Description** localizations: Commuter (*year-round rider pass*) and Explorer (*month-to-month rider pass*).
  - [ ] Upload a **Review Screenshot** (any paywall screenshot) under **Review Information** on Commuter, Explorer, and Emerald.
  - [x] `net.rozar.soundly.pro.annual` — *Soundly Pro: Commuter*, Auto-Renewable, 1 Year, **$9.99** (Rank 1) + **Introductory Offer: 1 Month Free** + **Seattle Launch Offer Codes (`SEATTLE` = 3 Months Free, `SEATTLE6` = 6 Months Free; *Combine with Introductory Offer = No*)** — *created (Prepare for Submission); confirm the 1-Month Free intro offer + `SEATTLE` / `SEATTLE6` codes are added*
  - [x] `net.rozar.soundly.pro.monthly` — *Soundly Pro: Explorer*, Auto-Renewable, 1 Month, **$0.99** (Rank 2; no introductory trial) — *created (Prepare for Submission)*
- [x] **In-App Purchases** → Create **Non-Consumable**:
  - [x] `net.rozar.soundly.pro.emerald` — *Soundly Pro: Emerald*, **$39.99** — *created as **`net.rozar.soundly.pro.emerald`** (Prepare for Submission); code updated to match*
- [ ] **App Store Server Notifications V2** *(when backend webhook in `PRO_FINANCIAL_AND_GCP_ARCHITECTURE.md` is deployed)*:
  - Go to **Apps → Soundly → General → App Information → App Store Server Notifications** and paste your Cloud Run production & sandbox webhook URLs.
  - Generate an **In-App Purchase Key (`.p8`)** under **Users and Access → Integrations → In-App Purchase** and store it in GCP Secret Manager.
- [ ] **Sandbox Tester:** Go to **Users and Access → Sandbox → Testers** → **+** to create a fake sandbox Apple ID (e.g., `sandbox+1@rozar.net`) for testing purchases/renewals on your iPhone without getting charged.

---

## Phase 4.5 — Share Soundly with Friends via TestFlight

TestFlight is Apple's free beta channel. Friends install the **TestFlight** app, tap your invite, and get Soundly with automatic updates and a built-in screenshot feedback button.

### 4.5.1 One-Time Prep
- [x] App record exists in App Store Connect (Phase 4.1).
- [x] Add `ITSAppUsesNonExemptEncryption = NO` to the app's Info.plist (Soundly only uses standard HTTPS), so Apple stops asking the export-compliance question on every upload. *(done in `Soundly-Info.plist`)*
- [ ] Create a **demo login** in Firebase Auth (email/password, e.g. `review@rozar.net`) for Beta App Review, since Soundly opens to a sign-in screen.

### 4.5.2 Upload a Build
- [x] Bump **Build** in Xcode (`1` → `2` → `3`…) before every upload. **Version** can stay `1.0`. *(Build set to `2`)*
- [ ] Select **Any iOS Device (arm64)** → **Product → Archive**.
- [ ] In the Organizer: **Distribute App → TestFlight & App Store → Distribute**.
- [ ] Wait ~10–30 minutes until the build shows **Ready to Test** under **TestFlight → iOS Builds**.

### 4.5.3 Invite Testers

| | **Internal Testing** | **External Testing** |
| :--- | :--- | :--- |
| **Who** | Up to 100 people added as App Store Connect users | Up to 10,000 people by email or public link |
| **Apple review** | None, available right after processing | First build needs **Beta App Review** (usually < 24 hrs) |
| **Best for** | 2–5 close friends, today | Seattle riders, `r/Seattle`, QR codes (Stage 6) |
| **Setup** | **Users and Access → +** (role: *Customer Support* or *Developer*), then **TestFlight → Internal Testing → +** | **TestFlight → External Testing → +** group → add build → enable **Public Link** |

For **External Testing**, fill in **TestFlight → Test Information**:
- [ ] **Beta App Description** (what to test: live arrivals, widget, Live Activities, Saved Routes)
- [ ] **Feedback Email:** `support@rozar.net`
- [ ] **Privacy Policy URL** (Stage 5)
- [ ] **Sign-In Information:** the Firebase demo login from 4.5.1

### 4.5.4 What Testers Experience
- **Pro purchases cost $0.00:** TestFlight always uses StoreKit Sandbox, so testers can buy Explorer / Commuter / Emerald and run the 1-Month Free trial without being charged.
- **No "Simulate Pro Tier" toggle:** it's `#if DEBUG`-only, and TestFlight builds are Release.
- **Widgets, App Groups & Sign in with Apple work** (signed with the paid team).
- **Crashlytics & Analytics** report to `soundly-prod-515523`.
- **Builds expire after 90 days**, so upload a fresh build before then.
- Optional: hand out `SEATTLE` / `SEATTLE6` offer codes (Phase 4.3) so testers can try the redemption flow.

**Done when:** at least 2 friends have installed Soundly from TestFlight, added the widget, and sent feedback.

---

## Phase 5 — Converting Individual → Rozar LLC Later (Zero Migration)

When you are ready to formalize **Rozar LLC** (before or after launch—both work cleanly!), follow this exact sequence so nothing breaks.

### 5.1 Form Rozar LLC & Get Your Free D-U-N-S Number (1–2 weeks elapsed)
1. **Register Rozar LLC** (e.g., Washington Secretary of State online filing) and get your **IRS EIN** online at [irs.gov](https://www.irs.gov) (free, instant on weekdays; keep the **CP 575** PDF letter).
2. **Open a Rozar LLC business checking account** using your Articles of Formation + EIN.
3. **Ensure `rozar.net` is live** with basic company contact info (Apple and Dun & Bradstreet verify that the organization has a live public web presence matching its domain).
4. **Request a FREE D-U-N-S Number through Apple's portal** (never pay D&B's $229 expedite upsell):
   - Go to **[developer.apple.com/enroll/duns-lookup](https://developer.apple.com/enroll/duns-lookup/)**.
   - Search for `Rozar LLC` at your registered business address.
   - If not listed yet, click **Submit your information** right on Apple's page—Apple routes developer requests through a free priority D&B queue (typically **5 business days** by email, plus 2 business days to sync into Apple's database).

### 5.2 Convert Your Apple Developer Account In-Place
1. Go to **[developer.apple.com/contact/Apple-ID](https://developer.apple.com/contact/)** → **Membership and Account → Individual to Organization Membership Conversion**.
2. Submit your **Rozar LLC legal name**, **D-U-N-S number**, **business address**, **`rozar.net` website**, and a **`@rozar.net` work email** (Apple requires a custom domain email—not `@gmail.com`—for Organization verification).
3. Apple Developer Support will email/call briefly (2 min verification that you are the founder/owner of Rozar LLC) and send an updated Organization agreement to sign.
4. Once signed:
   - Your App Store **Seller** name automatically updates from `Marcus Curry` to **`Rozar LLC`**.
   - Your **Team ID stays identical** (`net.rozar.soundly`, `group.net.rozar.soundly`, Sign in with Apple user IDs, ratings, reviews, and active Soundly Pro subscriptions remain 100% untouched).
   - You do **not** pay another $99—your remaining subscription year carries right over.

### 5.3 Switch Payouts/Taxes & Decouple Your Personal Apple ID
1. **Update Tax & Banking to Rozar LLC:**
   - In **App Store Connect → Business**, submit a new **W-9** under `Rozar LLC` + your **EIN**, and switch **Banking** to your Rozar LLC business bank account.
2. **Create a Dedicated `@rozar.net` Apple Account & Transfer Ownership (Optional but Recommended):**
   - Create a dedicated Apple Account at [account.apple.com](https://account.apple.com) using `admin@rozar.net` (or `apple@rozar.net`) with 2FA enabled.
   - In **App Store Connect → Users and Access** (or `developer.apple.com/account` → **People**), invite `admin@rozar.net` with **Admin** access and accept the invite.
   - Open `developer.apple.com/account` → **Membership Details** → click **Transfer Account Holder Role** → select `admin@rozar.net`.
   - Once accepted, `admin@rozar.net` is the legal **Account Holder** for Rozar LLC, and you can keep your personal Apple ID on the team as a regular **Admin / Developer** (for convenient Xcode builds) or remove it whenever you want.

---

## Quick Reference — Soundly's Permanent Apple Identifiers

| Resource | Exact Value | Target / Location |
| :--- | :--- | :--- |
| **Main App Bundle ID** | `net.rozar.soundly` | `Soundly` target (`project.pbxproj`) & Firebase iOS App |
| **Widget Bundle ID** | `net.rozar.soundly.TransitWidget` | `TransitWidget` target (`project.pbxproj`) |
| **Shared App Group** | `group.net.rozar.soundly` | `Soundly.entitlements`, `TransitWidget.entitlements`, `SharedStore.swift` |
| **App Category** | `Navigation` (`public.app-category.navigation`) | Xcode Identity & App Store Connect Primary Category |
| **Pro Subscription Group** | `Soundly Pro` | App Store Connect → Subscriptions |
| **Pro Explorer (Monthly) ID** | `net.rozar.soundly.pro.monthly` | Auto-Renewable ($0.99/mo · *Soundly Pro: Explorer*) |
| **Pro Commuter (Annual) ID** | `net.rozar.soundly.pro.annual` | Auto-Renewable ($9.99/yr · *Soundly Pro: Commuter* · 1-Month Free trial) |
| **Pro Emerald (Lifetime) ID** | `net.rozar.soundly.pro.emerald` | Non-Consumable ($39.99 once · *Soundly Pro: Emerald*) |
