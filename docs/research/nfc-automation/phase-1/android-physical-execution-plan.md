# Android physical execution plan — NTAG215

Execution-ready. Follow top to bottom; record every result. **Nothing here has been run.**
Companion matrix: `android-ntag215-checklist.md` (expectations) · `android-test-matrix.md` (software status).

---

## 1. Equipment

| Item | Requirement | Why |
|---|---|---|
| Android phone | Android 8+, **working NFC**, developer options on | Reader mode and tag writing |
| NTAG215 stickers | **5 minimum** (see breakdown) | Destruction of one must not end the run |
| Second NFC reader | second phone with any NFC tag app, **or** the iPhone | Independent read-back proof (A-03, F-01) |
| Flint APK | `:app:assembleRelease` output (3.2 MB) **or** a debug build for the corrupt-store case | Same artefact that was scanned |
| Charging cable | keep the phone above 40 % | NFC writes fail on a dying device |
| Screen recorder | phone's built-in recorder | Evidence for trigger/lifecycle cases |

**Sticker budget (5):**

| # | Use |
|---|---|
| 1 | Happy path: program → register → trigger (A-01…A-03, B-01) |
| 2 | Refusal cases: pre-write a text record (A-05) |
| 3 | Read-only case (A-06) — this one is **sacrificed**: lock it with a third-party tool, never with Flint |
| 4 | Interrupted write + unverified read-back (A-08, A-09) |
| 5 | Cross-device exchange with iOS (F-01, F-02) |

## 2. Prerequisites (all must be true before row A-01)

| # | Check | How |
|---|---|---|
| P1 | NFC is ON | Settings → Connected devices → NFC; record the toggle state |
| P2 | App installed and launched once | Today screen renders |
| P3 | **Accessibility service ON** (or explicitly record that you are testing the backup path) | Without it every trigger refuses with a prerequisite message — correct behaviour, not a bug |
| P4 | A saved app group exists with **at least 2 apps** | Rules → New block rule → pick apps → save as a group; name it `QA-Group-A` |
| P5 | A second saved group exists with **no apps** (websites only) if constructible | Needed for B-09/D-04 |
| P6 | Screen lock is enabled (PIN/pattern) | Case C-02 |
| P7 | Phone not charging from a PC that auto-mounts (can disturb NFC) | - |
| P8 | **Display over other apps** granted | Without it Flint reports *"Blocking is off"* and **cannot show the block screen**, so any blocking case is meaningless. Settings → Apps → Flint → Display over other apps |
| P9 | Usage Access granted (when testing the backup path without accessibility) | The backup path reacts a moment later and cannot filter websites; accessibility is the instant path |

Record: phone model, Android version, app version, sticker batch, date/time, tester.

## 3. First physical sequence (do these seven before anything else)

The brief's order was "register → program". A blank NTAG215 carries no Flint payload, so it cannot be
registered until it has been programmed. The correct first-run order is:

| Step | Case | What it proves |
|---|---|---|
| 1 | **A-01** program a blank sticker | The write path exists and works |
| 2 | **A-03** read it with a second reader | The bytes on the sticker are the contract |
| 3 | **A-02** register it with an alias + `QA-Group-A` | Registration binds the token |
| 4 | **B-01** tap it with the app on Today | The session starts, named with the alias |
| 5 | **D-03** verify the running session targets `QA-Group-A` (open a blocked app from that group) | The **correct group** was used |
| 6 | **C-07** force-stop, relaunch | Persistence across process death |
| 7 | **B-01** tap again | The flow is repeatable |

**Stop the run if A-01 or A-03 fails** — nothing downstream is meaningful without a correctly
programmed sticker.

## 4. The 44 cases

Legend for **Result**: `PASS` / `FAIL` / `BLOCKED` / `NOT RUN`. Never mark PASS without the listed
evidence.

### A. Programming

| ID | Action | Expected | Evidence | Result |
|---|---|---|---|---|
| A-01 | NFC tags → **Program a new sticker** → hold a blank NTAG215 still | "Sticker written. Name it below." form opens | Recording + token prefix | |
| A-02 | Name `Bedtime`, choose `QA-Group-A`, 30 min, Easy → Save | Row appears with alias + group | Screenshot | |
| A-03 | Read the sticker with a second reader/app | `application/x-flint-nfc`, 19 bytes, `01`, flags `00` | Dump | |
| A-04 | Program the **same** sticker again | "already has a Flint tag"; token unchanged | Screenshot + dump | |
| A-05 | Program a sticker already holding a text/URL record | Refused "already holds other data"; **record intact** | Screenshot + re-read | |
| A-06 | Program the read-only sticker | Refused "locked"; no write attempted | Screenshot | |
| A-07 | Program a sticker whose Flint record was corrupted byte-by-byte | Refused "damaged Flint record"; not overwritten | Screenshot + dump | |
| A-08 | Pull the phone away mid-write | "moved away before it finished"; no success | Recording | |
| A-09 | Program a sticker where read-back is impossible (see §5) | **"written, but it couldn't be confirmed"** — never the clean "written" message | Screenshot | |
| A-10 | Program 5 stickers in a row | 5 distinct tokens, no duplicates | Token list | |

### B. Trigger and safety

| ID | Action | Expected | Evidence | Result |
|---|---|---|---|---|
| B-01 | Tap a registered sticker, app on Today | Session starts, named with the alias | Recording | |
| B-02 | While that session runs, tap again | Refused by the engine; running session untouched | Recording | |
| B-03 | Turn accessibility OFF, tap | Refused by the real prerequisite gate with its reason | Recording | |
| B-04 | Harder sticker: tap, then request a break | Harder wait applies exactly as a manual start | Recording | |
| B-05 | Tap twice within 2 s | One session; second "already handled" | Recording | |
| B-06 | Hold the phone on the sticker 5 s | At most one start; no attempt loop | Recording | |
| B-07 | Tap a sticker that was never registered | "isn't registered on this device" | Recording | |
| B-08 | Tap a transport card / hotel key | Silently ignored, no crash | Recording | |
| B-09 | Tap a sticker with one payload byte flipped | "Not a Flint tag" | Recording | |
| B-10 | Disable the tag in the list, then tap | "turned off"; no session | Recording | |
| B-11 | Remove the registration, then tap | "isn't registered"; no session | Recording | |

### C. Lifecycle

| ID | Action | Expected | Evidence | Result |
|---|---|---|---|---|
| C-01 | Tap with the app in the background | Nothing | Recording | |
| C-02 | Tap with the screen locked | Nothing | Recording | |
| C-03 | NFC off in Quick Settings while the app is open | Reader disables; "NFC is turned off" | Recording | |
| C-04 | NFC back on | Reader re-arms without leaving the screen | Recording | |
| C-05 | Leave the NFC screen and return | Reader re-arms; no duplicate session | Recording | |
| C-06 | Rotate / recreate the Activity, then tap | Reader re-arms on the new Activity; tap works | Recording | |
| C-07 | Force-stop, relaunch, tap | Registrations intact; tap works | Recording | |
| C-08 | Reboot the phone, tap | Registrations intact; tap works | Recording | |
| C-09 | Reinstall the app, tap | Not registered (local-only); sticker re-registers normally | Recording | |
| C-10 | Open NFC tags, **don't** press scan, tap | **Nothing** (accepted F-02 limitation) | Recording | |
| C-11 | Lock, unlock, tap **before** opening Flint | Nothing; no session, no notification | Recording | |

### D. Targets and groups

| ID | Action | Expected | Evidence | Result |
|---|---|---|---|---|
| D-01 | Delete `QA-Group-A`, tap the sticker | "selection no longer exists"; **no fallback** | Recording | |
| D-02 | Rename the group, look at the row | New name shown; alias unchanged | Screenshot | |
| D-03 | Reassign to another group, tap, open a blocked app | The **new** group is enforced | Recording | |
| D-04 | Reassign to the websites-only group, tap | Refused "no apps" | Screenshot | |
| D-05 | If duplicate group ids can be produced, tap | Refused as ambiguous; nothing starts | Screenshot | |

### E. Corrupt state

| ID | Action | Expected | Evidence | Result |
|---|---|---|---|---|
| E-01 | Debug build only: corrupt the NFC value, open NFC tags | "couldn't be loaded. Nothing was deleted." | Screenshot | |
| E-02 | From E-01, Reset NFC tags → confirm | Registry cleared; **rules and history untouched** | Screenshot + rules | |
| E-03 | From E-01, tap a previously registered sticker | No session; nothing silently rebound | Recording | |

### F. Cross-device

| ID | Action | Expected | Evidence | Result |
|---|---|---|---|---|
| F-01 | Android-programmed sticker → read on iPhone | Same 19 bytes; iOS offers to register it | Dump + screenshots | |
| F-02 | iOS-programmed sticker (if the Mac writer exists later) → read on Android | Same | Dump | |

### G. Accessibility

| ID | Action | Expected | Evidence | Result |
|---|---|---|---|---|
| G-01 | TalkBack through the NFC tags screen | Every control has label + role; switches announce state | Recording | |
| G-02 | Font scale 200 % | No clipped controls | Screenshot | |

## 5. The three write-failure cases in detail

### A-08 — interrupted write
Program a sticker, then lift the phone **about 1 cm** as soon as the UI shows "Writing sticker…".
Expected: `Refused` with "moved away before it finished". If instead the app reports success, the tag
must be re-read (A-03): a sticker with no valid payload is a **defect**, not a retry.

### A-09 — unverified read-back
The writer can only confirm a sticker that stays readable on the same connection. A tag discovered as
`NdefFormatable` may not advertise `Ndef` until re-discovered, so the code reports
`UnverifiedWrite` ("written, but it couldn't be confirmed"). To hit it: use a factory-blank NTAG215
that is not pre-formatted (most are pre-formatted — try several). Record which message appeared.
**A clean "Sticker written." after an unverifiable format is a defect.**

### A-05 — occupied sticker
Write a plain text record with a third-party app first, then attempt programming. The record must
still be readable afterwards. Overwrite = **defect**.

## 6. Duplicate taps, reassignment, disabled, lifecycle (required set)

These are covered by named rows, listed here for the reviewer:

| Concern | Rows |
|---|---|
| Duplicate taps | **B-05** (2 s window), **B-06** (hold), **B-02** (while a timer runs) |
| Reassignment | **D-03** (new group enforced), **D-04** (empty group refused), **C-05** (re-entry) |
| Disabled tags | **B-10** (no session), plus re-enable and retest |
| Interrupted / failed write | **A-08**, **A-09**, **A-05**, **A-06**, **A-07** |
| Lifecycle | **C-01**–**C-11** |

## 7. Recording template

Copy per run:

```
Tester / date / phone / Android / app version / sticker batch:
Case: ___
Precondition actually verified (not assumed):
Action performed:
Observed message (verbatim):
Evidence file:
Result: PASS | FAIL | BLOCKED | NOT RUN
If FAIL: expected vs observed, timestamp, recording name
```

## 8. Exit criteria

- All 44 rows have a recorded result with evidence.
- Every FAIL has a reproduction and a timestamped recording.
- A-01…A-03, B-01, D-03, C-07 are **PASS** — without those, the feature is not demonstrated.
- The three write-failure cases (A-05, A-08, A-09) never report a clean success.

Only then may anyone describe physical NFC as validated.
