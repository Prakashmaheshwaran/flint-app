# D-14 — Privacy responsibility proposal

**Status: PROPOSAL ONLY. No privacy review has occurred, and no approval is claimed.**
**The privacy owner is unassigned — awaiting your explicit assignment.**

---

## 1. Why this needs an owner before implementation

NFC adds a **new class of local data** (tag registrations) and a **new way to start protected
sessions**. Neither is technically sensitive, but both are user-visible behaviours inside a
privacy-first product whose brand is "no accounts, no analytics, tell the truth". Getting the
disclosure wrong costs more than the feature is worth.

---

## 2. Proposed responsibilities

| Responsibility | Proposed owner | Scope |
| --- | --- | --- |
| **NFC privacy disclosure** (what is stored, where, for how long) | *Privacy owner — TBD* | Privacy policy text, App Store privacy answers, Play Data Safety form |
| **Registration-flow review** (what the UI promises vs what it does) | *Privacy owner + one developer* | Add/edit/remove tag flows, "what happens when I tap" copy |
| **Trigger-behaviour review** (start-only, no weakening, no silent actions) | *Both developers* | Resolver decisions, confirmation funnel, history entries |
| **Store metadata sign-off** | *Privacy owner* | Apple 5.1.1 strings, Google Data Safety, `NFCReaderUsageDescription` wording |
| **Local-data deletion audit** | *Privacy owner* | Removing a tag, clearing app data, uninstall |

**Recommendation:** the privacy owner is the person who will also sign the store forms, because the
same statements appear in three places (policy, App Store, Play Console) and must not drift.

---

## 3. What must be documented for users

| Item | Statement (draft, for the owner to rewrite) |
| --- | --- |
| Purpose | NFC tags are optional shortcuts that start a focus session you already configured |
| What is read | A random identifier written on your sticker |
| What is stored **on your device** | The identifier, the name you give it, the selection it starts, and the duration/break level |
| What is **not** stored | Nothing about the tap itself beyond the normal focus history entry |
| Where it goes | **Nowhere.** No account, no server, no analytics; the Android release has no network permission |
| Retention | Until you remove the tag or clear Flint's data |
| Deletion | Removing a tag deletes its mapping immediately; the sticker becomes inert on this device |
| Backups | iOS device backups may include tag names (Android backups are disabled) |

---

## 4. Does any NFC data leave the device?

**No.** Verified constraints:

- Android release | no `INTERNET` permission; `allowBackup="false"`.
- iOS | no backend, no analytics SDK, no network use in the trigger path.
- The tag payload contains an opaque random token — no user text, no rule names, no identifiers that
  map to a person.
- Focus history records only the session and an `originRoute`/`source` value — never the token.

The only egress risk is **user-initiated**: a screenshot or a support request that includes a tag
name. That is ordinary user behaviour, not a data flow Flint creates.

---

## 5. Retention and deletion

| Action | Effect |
| --- | --- |
| Remove a tag in Flint | Registration deleted immediately; sticker becomes `NOOP_UNKNOWN` on this device |
| Clear app data / reinstall | All registrations gone (Android backup disabled; iOS may restore from backup) |
| Uninstall | Same as above |
| Server-side deletion | **Not applicable** — there is no server |

No remote revocation exists or is needed. A lost sticker is neutralised by removing its mapping.

---

## 6. What this proposal does **not** do

- It does not assert that a privacy review happened.
- It does not choose the owner.
- It does not change any policy text, store form, or in-app string.
- It does not claim App Store or Play approval.

**Awaiting your assignment of the privacy owner. Until then D-14 stays open and no privacy surface is
modified.**
