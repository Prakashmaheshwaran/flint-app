# Apple Developer Account Holder — NFC entitlement checklist (D-13)

**Purpose:** establish, with evidence, whether `com.flint.peakfocus` can use Core NFC, and — if not —
submit the entitlement request.
**Owner:** the **Apple Developer Account Holder** (only they can see or change capabilities).
**Host required:** **macOS with Xcode**, signed into the account.

## Status — three distinct states (do not conflate)

| State | Value |
| --- | --- |
| Entitlement **investigation authorised** | ✅ **YES** (this stage) |
| Entitlement **request submitted to Apple** | ❌ **NO** — no request exists; no Account Holder evidence recorded |
| Apple **approval received** | ❌ **NO** — nothing confirmed by Apple |

> **The entitlement is NOT approved, and it is not "pending" either — no request has been filed.**
> Only Apple can change the third row; only the Account Holder can change the second.

**Progress: 0 of 12 steps complete.**

> **Authorisation boundary:** this stage authorises *preparing* this checklist only.
> **Do not** change signing, entitlements, provisioning profiles, or `project.yml` yet.
> Steps marked 🔒 are deliberately blocked until the owner separately authorises implementation.

---

## 1. What is known today (verified from the repository)

| Fact | Evidence |
| --- | --- |
| `Flint.entitlements` contains only `com.apple.developer.family-controls` + app-groups | `ios-app/Flint/Flint.entitlements` |
| `com.apple.developer.nfc.readersession.formats` is **absent** | same file |
| `NFCReaderUsageDescription` is **absent** from all iOS sources/config | repo-wide search: matches only in research docs |
| No signing team or identity is committed | `ios-app/Config/Signing.xcconfig` states it contains none; `Signing.local.xcconfig` is untracked |
| No entitlement request has ever been submitted | `docs/store/ios/review-notes.md` |
| Deployment target is iOS 16.0 (Core NFC needs 11/13) | `ios-app/project.yml:18-19` |

---

## 2. Questions this checklist must answer

1. **Q1** — Is *Near Field Communication Tag Reading* selectable for App ID `com.flint.peakfocus`?
2. **Q2** — If yes, which values does Xcode write into
   `com.apple.developer.nfc.readersession.formats`: **`TAG`**, **`NDEF`**, or **both**?
   *(Apple's current entitlement page documents only `TAG`; this is open question U3.)*
3. **Q3** — Does the portal App ID show the capability, and does the provisioning profile regenerate
   with it?
4. **Q4** — If not selectable: is a request required, has it been submitted, and what is its status?

---

## 3. Steps (read-only until step 8)

| # | Step | Evidence to capture | Done |
| --- | --- | --- | --- |
| 1 | Confirm you are on macOS with Xcode; record `xcodebuild -version` and macOS version | versions | ☐ |
| 2 | Confirm you are signed in as (or have access from) the **Account Holder** for team `__________` | team ID only — **never** a password, key or session token | ☐ |
| 3 | `cd ios-app && make ios-gen` → confirm `Flint.xcodeproj` regenerates | command output | ☐ |
| 4 | Baseline: `grep -c nfc ios-app/Flint/Flint.entitlements` → expect **0** | output | ☐ |
| 5 | Open the project → target **Flint** → **Signing & Capabilities** → **+ Capability** → search *Near Field Communication Tag Reading* | screenshot | ☐ |
| 6 | Record whether it is **selectable**, **greyed out**, or **requires a request** | screenshot + note | ☐ |
| 7 | Portal: Certificates, Identifiers & Profiles → Identifiers → `com.flint.peakfocus` → Capabilities → is NFC Tag Reading listed/enabled? | screenshot (redact team ID if desired) | ☐ |
| 8 🔒 | **Only if separately authorised:** enable the capability in Xcode and let it write the entitlement | resulting `Flint.entitlements` diff | ☐ |
| 9 🔒 | **Only if separately authorised:** record the exact `formats` array written | the array (answers Q2) | ☐ |
| 10 | If **not selectable**: submit an entitlement request modelled on the Family Controls request already documented in `docs/store/ios/review-notes.md` | submission reference + date | ☐ |
| 11 | Record the outcome. **Do not predict a turnaround time.** | status | ☐ |
| 12 | If refused in writing, escalate: decide between the Shortcuts-NFC fallback and dropping iOS NFC (D-12) | decision record | ☐ |

---

## 4. Decision tree — and what each outcome means for the feature

| Outcome | Consequence |
| --- | --- |
| Selectable, `TAG` granted | Full plan: foreground scan + UID hint available. Proceed to S4. |
| Selectable, `NDEF` only | **Still viable.** The contract is token-authoritative; `uidHintHex` stays null. UID never required. |
| Selectable, both | Full plan. |
| Requires a request | **iOS is blocked** until answered. Android proceeds independently. |
| Refused | iOS NFC cannot ship. Either adopt the Shortcuts NFC fallback (no per-tag mapping) or drop iOS from the feature. |

**Note:** because the S2 contract was deliberately designed without a UID dependency, an `NDEF`-only
grant is **not** a blocker — this is the direct payoff of the Phase 0 decision to demote UID.

---

## 5. What must NOT be done in this stage

- ❌ Do not add `com.apple.developer.nfc.readersession.formats` to `Flint.entitlements`.
- ❌ Do not add `NFCReaderUsageDescription` to `project.yml`.
- ❌ Do not regenerate or edit provisioning profiles.
- ❌ Do not change `DEVELOPMENT_TEAM` or `Signing.local.xcconfig`.
- ❌ Do not create App Store Connect records or App Clips registrations.

**Reason:** the authorisation for this stage is G0 + S2. Entitlement changes are S4 work and require a
separate approval.

---

## 6. Handling of sensitive material

- Record the **Team ID** and capability names only.
- Never paste passwords, API keys, provisioning profile contents, or session tokens into this file or
  any research document.
- Screenshots must not show other teams' identifiers or personal account details.
- If an unexpected credential appears in a file, stop and report it rather than copying it.

---

## 7. Record sheet

| Field | Value |
| --- | --- |
| Xcode version | |
| macOS version | |
| Team ID (ID only) | |
| Q1 capability selectable? | ☐ yes ☐ no ☐ requires request |
| Q2 formats array written | |
| Q3 portal + profile confirmed? | ☐ yes ☐ no |
| Q4 request submitted (date/ref) | |
| Outcome | |
| Date completed | |

---

## 8. Cross-references

- `phase-0-validation/ios-entitlement-validation.md` — current BLOCKED assessment
- `phase-0-validation/ios-entitlement-execution-checklist.md` — the fuller 14-step version (superseded
  for this stage by the reduced, authorisation-respecting list above)
- `04-react-native-expo-research.md` — precedent for App Review rejection over this entitlement (issue #805)
- `docs/store/ios/review-notes.md` — Family Controls request pattern to model the text on
