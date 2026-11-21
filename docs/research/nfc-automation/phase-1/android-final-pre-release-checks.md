# Android final pre-release checks — A-1 (cancellation) and A-3 (release lint)

**Scope:** only these two tasks. No production, architecture, iOS, engine, arbiter, protection,
blocking, streaks or history changes.

---

## 1. Files changed

| File | Change |
| --- | --- |
| `android-app/core/core-nfc/src/test/kotlin/com/flint/peakfocus/core/nfc/NfcTriggerCoordinatorTest.kt` | **+1 test** (A-1). Test-only. |

No other file was touched. The debug-only simulator, the release APK, and every production source
remain exactly as reviewed.

---

## 2. A-1 — cancellation propagation regression test

**What it proves**, using the production coordinator with a controlled `NfcSessionStartPort`:

| Requirement | Assertion |
| --- | --- |
| Propagates to the caller | the call throws instead of returning |
| Not converted into `Refused` | `fail(...)` fires if any `NfcTriggerOutcome` is returned |
| No success emitted | same — no outcome is produced at all |
| No session persisted | the registry contents are compared before/after and must be identical |
| Cancellation semantics intact | `assertSame` — the **identical** `CancellationException` instance escapes (not a wrapper, not a copy) |

Test body (abridged):

```kotlin
val cancellation = CancellationException("user left the screen")
val port = object : NfcSessionStartPort {
    override suspend fun start(...) = throw cancellation
}
try {
    coordinator.onTagPayload(NfcPayload.encode(token))
    fail("cancellation must escape")
} catch (thrown: CancellationException) {
    assertSame(cancellation, thrown)
}
assertEquals(before, registry.all())
```

**Exact output:**

```
BUILD SUCCESSFUL in 1m 6s
NfcTriggerCoordinatorTest: 18 tests, 0 failures
  PASS: a cancellation from the session path propagates unchanged and persists nothing
```

A-1 closed: previously source-only, now **verified by an executed test**.

---

## 3. A-3 — release lint

**Environment:** network-enabled run (no `--offline`), which resolved the lint classpath
(`androidx.annotation:annotation-experimental:1.4.0`) that the earlier offline attempt could not.

```bat
gradlew :app:lintVitalRelease :feature:feature-nfc:lintRelease --no-daemon
```

**Result:**

```
BUILD SUCCESSFUL in 3m 39s
```

| Task | Report | Outcome |
| --- | --- | --- |
| `:app:lintVitalRelease` | `app/build/intermediates/lint_vital_intermediate_text_report/release/…/lint-results-release.txt` | **No issues found.** |
| `:feature:feature-nfc:lintRelease` | `feature/feature-nfc/build/reports/lint-results-release.txt` | **0 errors, 1 warning** |

The single warning:

```
feature-nfc/build.gradle.kts:20: Warning: A newer version of compileSdk than 35 is available: 37
[GradleDependency]
```

That is the standard "newer dependency/platform available" advisory; `compileSdk = 35` matches the
existing library modules (`feature-settings` etc.). **No lint configuration was changed, nothing was
suppressed, and no check was disabled** to obtain this result.

---

## 4. Release exclusion still holds

Re-scanned the built APKs after these checks:

| APK | contains `NfcSimulatorActivity` |
| --- | --- |
| `app-release.apk` | **false** |
| `app-debug.apk` | **true** |
| `app-release.apk` contains `NfcTagsScreen` | **true** (control against a false negative) |

The debug-only simulator is preserved and remains absent from the release binary.

---

## 5. Git integrity

| Check | Result |
| --- | --- |
| Worktree | `feat/nfc-phase1-s2` @ `491afca`, **0 commits ahead** |
| Original checkout | `feat/streaks-experience`, unchanged |
| Files changed by this task | 1 test file |
| Production / debug-simulator / manifest files | **unchanged** |
| Commits / pushes / resets / cleans / stashes / amendments | **none** |

---

## 6. Status after A-1 and A-3

| Finding | Before | Now |
| --- | --- | --- |
| **A-1** cancellation rethrow | source-verified only | **closed** — executed test |
| **A-3** release lint | never run | **closed** — 0 errors; 1 informational `GradleDependency` warning |
| A-2 pre-existing failures | proven at baseline | unchanged (still pre-existing) |
| A-4 ambiguity unreachable in-app | informational | unchanged |
| A-5 session name = alias (D-07) | informational | unchanged |

Remaining before release: the physical-device matrix only. No further code work is authorised here.
