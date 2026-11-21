# Environment findings — pre-existing test failures (not NFC)

Two failures exist on this host that are **neither caused by, nor related to, the NFC work**. They
are recorded separately so they are never counted against this feature, and never "fixed" by editing
a test to match the machine.

Rule for anyone picking this up: a failure in this document is evidence about the **host**, not about
Flint. Do not change an assertion to make it pass here. Do not report the NFC suite as failing
because these are red.

---

## E-1 — Three `core-datastore` tests fail on real DataStore file locking

| | |
|---|---|
| **Tests** | `AccessStateStoreTest > actualDataStoreReopenRestoresCommittedGrantAndItsCounterTogether`<br>`OpenCreditStoreTest > PC-70 real Preferences DataStore reopen retains import credit and receipt with no replay debit`<br>`TimeLimitBootstrapMigrationTest > PC_70_PC_71_malformedLegacyValuesLeaveTheRealSharedDataStoreReadable` |
| **Module** | `:core:core-datastore` (344 tests total) |
| **Result** | 3 failed, 341 passed |
| **Classification** | **KNOWN BASELINE FAILURE — environment (Windows file locking)** |
| **NFC relevance** | None. No NFC class is loaded by these tests; `NfcTagStore` has its own suite, which passes. |

**Why:** each test opens a *real* `Preferences DataStore` file, closes it, and reopens it to prove
durability. On Windows the file handle is not released promptly enough for the reopen, so the second
open fails. The production code is not at fault, and the assertion being tested (durable reopen) is
exactly what those tests exist to protect — which is why they must not be weakened.

**Proof it is baseline, not a regression:** the same three tests fail at commit `491afca` in the
primary checkout, where no NFC code exists. They were recorded as baseline failures before this
feature branch began.

**How to confirm on this host:**
```powershell
cd android-app
.\gradlew.bat --project-cache-dir D:\flint-gradle-cache :core:core-datastore:test --offline
# expect: 344 tests completed, 3 failed  (the three above)
```

**Expected elsewhere:** they should pass on macOS/Linux and on CI, where file handles close
deterministically. If they pass there, that confirms the environment diagnosis.

---

## E-2 — One `feature-blocklist` test fails on JDK CLDR differences

| | |
|---|---|
| **Test** | `AppDetailCopyTest > times show the weekday only when not today` |
| **Module** | `:feature:feature-blocklist` (269 tests total) |
| **Result** | 1 failed, 268 passed |
| **Classification** | **KNOWN ENVIRONMENT FAILURE — JDK/CLDR version** |
| **NFC relevance** | None. The test and its implementation are **unmodified in this branch** (`git status` lists neither file). |

**Exact failure:**
```
org.junit.ComparisonFailure: expected:<1:30[<U+202F>]PM> but was:<1:30[ ]PM>
```

**Why:** the expectation string contains a **narrow no-break space** (U+202F) before `AM/PM`, which
recent CLDR data (JDK 20+) emits for `en-US`. The JDK running here reports **Microsoft JDK 17**
(`17.0.17+10-LTS`), whose CLDR emits a plain space. The formatting code is correct; the two runtimes
disagree about a typographic character.

**How to confirm on this host:**
```powershell
cd android-app
.\gradlew.bat --project-cache-dir D:\flint-gradle-cache :feature:feature-blocklist:testDebugUnitTest --offline
# expect: 269 tests completed, 1 failed (the one above)
```

**Expected elsewhere:** it passes under JDK 20+ (or wherever CLDR emits U+202F). If a future change
needs to run on both, normalise the separator in the assertion rather than deleting the test — but
that is a decision for the owners of that module, not for the NFC freeze.

---

## What this means for the NFC verdict

- The NFC suites are green: `:core:core-nfc:test` → **117 tests, 0 failures**.
- `NfcTagStoreTest` and `NfcSessionContextStoreTest` pass inside the same module that has E-1, which
  isolates E-1 from NFC storage entirely.
- Neither failure appears in any NFC execution path, and neither file involved is modified here.

**Therefore:** no NFC finding may be inferred from E-1 or E-2, and neither may be cited as evidence
that the feature regressed the app.
