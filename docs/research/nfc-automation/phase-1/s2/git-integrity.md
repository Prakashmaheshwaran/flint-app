# Git integrity report — original tree and isolated worktree

**Date:** 2026-11-14 · **Authorisation:** G0 + S2 only.

---

## 1. Original tree — `C:\Users\diino\Desktop\Contributions\flint-app`

| Item | Value |
| --- | --- |
| Branch | `feat/streaks-experience` |
| HEAD | `491afca3d4121f48eda0c94f1992b89264a8daa0` |
| `git status --porcelain` lines | **49** |
| Staged (index changed) | **9** |
| Unstaged (worktree modified, tracked) | **16** |
| Untracked lines | **24** (23 files/dirs + the research directory) |
| Files modified by this phase | **none** |
| Commits / pushes / resets / cleans / stashes / amends | **none** |

### 1.1 The 25-vs-44 discrepancy — reconciled exactly

Three different numbers appeared across reports. They are all correct; they measured **different
things**:

| Number | What it measured | Composition |
| --- | --- | --- |
| **49** | every `git status --porcelain` line | 25 tracked + 23 untracked + 1 research dir |
| **48** | the same, excluding `docs/research/nfc-automation/` | 25 tracked + 23 untracked |
| **44** | `git status --porcelain -- ios-app android-app connected-services scripts Makefile design` | **23 tracked + 21 untracked**, scoped to those six paths |
| **25** | tracked changes only, whole repo | **9 staged + 16 unstaged** (no file has both) |

**The 4-entry gap between 48 and 44** is exactly the entries that live outside those six paths:

| Entry | Kind |
| --- | --- |
| `.gitignore` | tracked, repo root |
| `CHANGELOG.md` | tracked, repo root |
| `.playwright-mcp/` | untracked, repo root (collapsed to one porcelain line) |
| `docs/verification/focus-streaks-device-acceptance.md` | untracked, `docs/` |

**The gap between 44 and 25** is the **21 untracked work-in-progress files** inside the app paths
(the streaks Kotlin/Swift sources, tests and verification scripts) which the 44 count includes and the
25 count does not.

So: **44 = "everything in the app trees, tracked and untracked"**; **25 = "tracked modifications
anywhere"**. Neither was ever a total file count of the repository's changes.

### 1.2 Staged (9) — untouched

```
android-app/blocking/blocking-accessibility/.../FlintAccessibilityService.kt
android-app/blocking/blocking-overlay/.../BlockScreenCoordinator.kt
android-app/blocking/blocking-overlay/src/test/.../FallbackLaunchGateTest.kt      (added)
android-app/blocking/blocking-overlay/src/testDebug/.../CoordinatorHooksTest.kt
android-app/blocking/blocking-resilience/.../BootReceiver.kt
android-app/feature/feature-blocklist/.../TimerArming.kt
android-app/feature/feature-blocklist/.../TimerViewModel.kt
android-app/feature/feature-blocklist/src/test/.../TimerArmingTest.kt
android-app/feature/feature-blocklist/src/test/.../TimerArmingViewModelTest.kt
```

### 1.3 Unstaged (16) — untouched

```
.gitignore
CHANGELOG.md
android-app/core/core-common/build.gradle.kts
android-app/core/core-common/.../ui/FlintControls.kt
android-app/core/core-history/.../FocusHistoryAggregator.kt
android-app/core/core-history/.../FocusHistoryText.kt
android-app/core/core-history/src/test/.../FocusHistoryContractTest.kt
android-app/feature/feature-blocklist/.../TimerScreen.kt
android-app/feature/feature-stats/.../FocusSessionsSection.kt
ios-app/Flint/Features/Stats/FocusHistoryModel.swift
ios-app/Flint/Features/Stats/FocusHistorySection.swift
ios-app/Flint/Features/Today/TodayView.swift
ios-app/Packages/FlintCore/Sources/FlintCore/FlintHistorySummary.swift
ios-app/Tests/FlintHistoryTests.swift
ios-app/Tests/FocusHistoryPresentationTests.swift
scripts/android-e2e.sh
```

### 1.4 Untracked (23 excluding research) — untouched

21 streaks files under `android-app/**` and `ios-app/**`, 6 local verification scripts under
`scripts/`, `.playwright-mcp/`, and `docs/verification/focus-streaks-device-acceptance.md`.
(Full paths available in the session transcript; none were read or written by S2.)

---

## 2. Isolated worktree — `C:\Users\diino\Desktop\Contributions\flint-nfc-phase1`

| Item | Value |
| --- | --- |
| Created by | `git worktree add … -b feat/nfc-phase1-s2 491afca` |
| Branch | `feat/nfc-phase1-s2` (new) |
| Base commit | `491afca` (same as the original tree's HEAD) |
| Working tree at creation | **clean (0 porcelain lines)** |
| Relationship to original | **linked worktree** — shares the object database, separate checkout |

Because it was created **from the commit**, it contains **none** of the 44 uncommitted entries. That
is the point: NFC work cannot touch the streaks work.

### 2.1 Files added by S2 (all new; nothing modified)

```
nfc-contract/java/FlintNfcContract.java        contract reference implementation
nfc-contract/java/ContractTests.java           conformance suite (99 assertions)
nfc-contract/kotlin/FlintNfcPayload.kt         Kotlin reference — NOT COMPILED
nfc-contract/swift/FlintNfcPayload.swift       Swift reference — NOT COMPILED
nfc-contract/payload-vectors.txt               fixture vectors
nfc-contract/test-output.txt                   captured run output
docs/research/nfc-automation/phase-1/s2/
  payload-specification.md
  registration-and-storage-contract.md
  resolver-and-debounce.md
  platform-compatibility.md
  d05-serialization-proposal.md
  test-report.md
  decision-register.md
  git-integrity.md
docs/research/nfc-automation/phase-1/apple-entitlement-checklist.md
nfc-contract/out/**                            compiled test artifacts (build output)
```

**No file in `android-app/`, `ios-app/`, `scripts/`, `Makefile`, `connected-services/`, or any Gradle /
Xcode / manifest file was created or modified** — in either tree.

### 2.2 State

| Check | Result |
| --- | --- |
| `git status --porcelain` in worktree | only the new files above (untracked) |
| Commits | **none** |
| Pushes | **none** |
| Original tree affected | **no** |

---

## 3. Pre-existing worktrees (not touched)

`git worktree list` also shows three unrelated worktrees created before this session:

```
D:/flint-build/prA-worktree        3e13b87  [fix/android-protection-r30]
D:/flint-build/prB-worktree        5906555  [feat/streaks-experience-prb]
D:/flint-pr-review/pr-269-docfix   93730e9  [docs/device-acceptance-2026-11-11]
```

**None were entered, read, modified, or removed.** They are listed here only so the inventory is
complete.

---

## 4. Operations explicitly not performed

`git reset` · `git clean` · `git stash` · `git checkout -- .` · `git restore` · `git commit` ·
`git push` · `git rebase` · `git merge` · branch deletion · force push · amend.

The only git mutations were the approved `git worktree add` (plus the branch it created) and
`git status` / `git rev-parse` reads.

---

## 5. How to verify this report

```bat
cd C:\Users\diino\Desktop\Contributions\flint-app
git rev-parse --short HEAD                 :: 491afca
git branch --show-current                  :: feat/streaks-experience
git status --porcelain | Measure-Object -Line   :: 49
git worktree list                          :: shows both trees

cd C:\Users\diino\Desktop\Contributions\flint-nfc-phase1
git rev-parse --short HEAD                 :: 491afca
git branch --show-current                  :: feat/nfc-phase1-s2
git status --porcelain                     :: only new S2 artifacts
```

## 6. Teardown (when you no longer need the worktree)

```bat
cd C:\Users\diino\Desktop\Contributions\flint-app
git worktree remove C:\Users\diino\Desktop\Contributions\flint-nfc-phase1
git branch -D feat/nfc-phase1-s2
```

Both commands are **destructive** and are listed here for your decision — they have **not** been run.

---

## 7. Final S2 state (after the O2 / D-15 / D-17 / D-14 / native-conformance pass)

### 7.1 Artifacts added since the first integrity report

```
nfc-contract/java/FlintNfcContract.java            + O2 dual-field model, table CRC, scalar counting
nfc-contract/java/ContractTests.java               170 assertions (was 99)
nfc-contract/kotlin-conformance/src/Contract.kt    Kotlin port of the contract
nfc-contract/kotlin-conformance/src/ContractTests.kt 73-assertion Kotlin suite
nfc-contract/kotlin-conformance/out/               compiled Kotlin classes (build output)
nfc-contract/kotlin-conformance/kotlin-test-output.txt
nfc-contract/swift-conformance/FlintNfcContractTests.swift   XCTest harness (NOT RUN)
docs/research/nfc-automation/phase-1/s2/
  o2-serialization-proposal.md
  d15-target-model-investigation.md
  d17-storage-design.md
  d14-privacy-responsibility-proposal.md
  native-conformance-results.md
```

### 7.2 Re-verified after that pass

| Check | Result |
| --- | --- |
| Original tree branch / HEAD | `feat/streaks-experience` / `491afca` — unchanged |
| Original tree porcelain lines | **49** — unchanged |
| Original tree staged / unstaged | **9 / 16** — unchanged |
| Worktree production paths (`android-app`, `ios-app`, `scripts`, `Makefile`, …) | **CLEAN** |
| Worktree new content | `docs/research/nfc-automation/` + `nfc-contract/` only |
| Commits / pushes / resets / cleans / stashes | **none** |

### 7.3 Note on build output

`nfc-contract/out/` and `nfc-contract/kotlin-conformance/out/` contain compiled classes from the
conformance runs. They are **untracked build artifacts outside any app module**. `.gitignore` was
**not** modified (that would be a repository change outside this authorisation). Delete them before
any commit if you prefer a clean tree.

---

## 8. State after the D-15 / D-17 approval pass

### 8.1 New artifacts

```
nfc-contract/swift-conformance/
  Package.swift                                   SwiftPM manifest (zero dependencies)
  Sources/FlintNfcContract/Contract.swift          Swift port of the contract
  Tests/FlintNfcContractTests/FlintNfcContractTests.swift   27 XCTest methods
  RUN-ON-MAC.md                                   exact execution instructions
  FlintNfcContractTests.swift                     superseded pointer stub
docs/research/nfc-automation/phase-1/s2/
  d15-id-collision-analysis.md
  d17-storage-and-restore-behavior.md
  decision-register.md                            (updated: D-20, D-21 added)
  d15-target-model-investigation.md               (final identifier recommendation appended)
  native-conformance-results.md                   (Swift section updated)
```

### 8.2 Re-verified

| Check | Result |
| --- | --- |
| Original tree branch / HEAD | `feat/streaks-experience` / `491afca` — unchanged |
| Original tree porcelain lines | **49** — unchanged |
| Original tree staged / unstaged | **9 / 16** — unchanged |
| Worktree production paths | **CLEAN** |
| Commits / pushes / resets / cleans / stashes | **none** |

### 8.3 Swift status

The Swift package is **prepared, not executed**. No Swift toolchain exists on this host. It must be
run on macOS via `nfc-contract/swift-conformance/RUN-ON-MAC.md`; until then, three-language parity
remains **2 of 3**.

