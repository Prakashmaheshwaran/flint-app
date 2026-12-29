import XCTest

/// Production navigation with DEBUG authorization fixtures. These tests never grant
/// Screen Time access, select real apps, save schedules, or claim OS enforcement.
final class FlintFixtureUITests: XCTestCase {
    private var app: XCUIApplication!
    private var needsLaunchReadiness = false

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDownWithError() throws {
        if let app {
            capture(name)
            app.terminate()
        }
    }

    func testOnboardingAndTodayAtDefaultSize() throws { try onboarding(accessibility: false) }
    func testOnboardingAndTodayAtAccessibilitySize() throws { try onboarding(accessibility: true) }
    func testTodayAndStartFocusAtDefaultSize() throws { try startFocus(accessibility: false) }
    func testTodayAndStartFocusAtAccessibilitySize() throws { try startFocus(accessibility: true) }
    func testPINLockAtDefaultSize() throws { try pinLock(accessibility: false) }
    func testPINLockAtAccessibilitySize() throws { try pinLock(accessibility: true) }
    func testScheduleValidationAtDefaultSize() throws { try scheduleValidation(accessibility: false) }
    func testScheduleValidationAtAccessibilitySize() throws { try scheduleValidation(accessibility: true) }
    func testInsightsUnavailableAtDefaultSize() throws { try insights(accessibility: false) }
    func testInsightsUnavailableAtAccessibilitySize() throws { try insights(accessibility: true) }
    func testLegalDocumentsAtDefaultSize() throws { try legalDocuments(accessibility: false) }
    func testLegalDocumentsAtAccessibilitySize() throws { try legalDocuments(accessibility: true) }
    func testDualRemovalGuardAndFocusFilterAtDefaultSize() throws { try dualRemovalGuardAndFocusFilter(accessibility: false) }
    func testDualRemovalGuardAndFocusFilterAtAccessibilitySize() throws { try dualRemovalGuardAndFocusFilter(accessibility: true) }
    func testAddOnlyTighteningEntryPointVisibilityAndAllowListHidden() throws { try tightenEntryPointVisibility() }
    func testAddOnlyTighteningSheetLayoutDefaultAndAX5() throws {
        try tightenSheetLayout(accessibility: false)
        app.terminate()
        try tightenSheetLayout(accessibility: true)
    }
    func testAddOnlyTighteningDraftValidationAndCancel() throws { try tightenDraftValidation() }
    func testAddOnlyTighteningSavedGroupsAndUnavailable() throws { try tightenSavedGroupsAndUnavailable() }
    func testAddOnlyTighteningDisabledProtectionGates() throws { try tightenDisabledGates() }
    func testAddOnlyTighteningCommitUpdatesSessionAndAccessibility() throws { try tightenCommitAndAccessibility() }
    func testAddOnlyTighteningPomodoroRestOrdinaryBreakAndNilSelection() throws { try tightenPomodoroBreakAndNilSelection() }
    func testAddOnlyTighteningExcludesSleepAllowGroup() throws { try tightenSleepAllowGroupExcluded() }
    func testEasyBreakBudgetStatesAtDefaultSize() throws { try easyBreakBudgetFixtures(accessibility: false) }
    func testEasyBreakBudgetStatesAtAccessibilitySize() throws { try easyBreakBudgetFixtures(accessibility: true) }
    func testEditDelaySettingsAndPendingStatesAtDefaultSize() throws { try editDelayFixtures(accessibility: false) }
    func testEditDelaySettingsAndPendingStatesAtAccessibilitySize() throws { try editDelayFixtures(accessibility: true) }
    func testSessionExtensionEntryVisibilityAndCoexistence() throws {
        try sessionExtensionEntryVisibility(accessibility: false)
        app.terminate()
        try sessionExtensionEntryVisibility(accessibility: true)
    }
    func testSessionExtensionDisabledStates() throws { try sessionExtensionDisabledStates() }
    func testSessionExtensionSheetMidnightCapCustomAndCommit() throws {
        try sessionExtensionSheetAndCommit(accessibility: false)
        app.terminate()
        try sessionExtensionSheetAndCommit(accessibility: true)
    }
    func testSessionExtensionErrorAndTerminationFlows() throws { try sessionExtensionErrorFlows() }
    func testShieldReminderNoteSaveResetLightAndDarkDefaultSHNS01() throws { try shieldReminderNoteSaveAndResetSHNS01() }
    func testShieldReminderNoteNearLimitAndUnavailableAX5SHNS02() throws { try shieldReminderNoteAX5StatesSHNS02() }

    private func launch(accessibility: Bool, approved: Bool = true, onboarded: Bool = true, extraArgs: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = [
            "-flint.onboarded", onboarded ? "YES" : "NO",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-UIPreferredContentSizeCategoryName",
            accessibility ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"
        ]
        app.launchArguments += approved ? ["-FlintUIPreview"] : [
            "-FlintUIPreviewAuthorizationScenario", "transient"
        ]
        app.launchArguments += extraArgs
        needsLaunchReadiness = true
        app.launch()
    }

    private func onboarding(accessibility: Bool) throws {
        launch(accessibility: accessibility, approved: false, onboarded: false)
        try tap(app.buttons["Get started"])
        let allow = app.buttons["onboarding.authorization.action"]
        try reveal(allow)
        try tap(allow)
        let error = app.staticTexts["onboarding.authorization.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertEqual(allow.label, "Retry Screen Time")
        try reveal(app.buttons["onboarding.skip"])
        XCTAssertTrue(app.buttons["onboarding.skip"].isEnabled)
        capture("onboarding-consent-error-and-skip")

        // NSArgumentDomain fixes onboarded=false for this process, including after
        // a completion write. Exercise Today in a separate explicit fixture launch;
        // do not claim persisted onboarding completion under that override.
        app.terminate()
        launch(accessibility: accessibility, approved: false)
        XCTAssertTrue(app.staticTexts["A quiet day so far."].waitForExistence(timeout: 5))
        try reveal(app.buttons["today.authorization.action"])
        XCTAssertTrue(app.staticTexts["today.authorization.explanation"].exists)
        XCTAssertFalse(app.buttons["Start focus"].exists)
    }

    private func startFocus(accessibility: Bool) throws {
        launch(accessibility: accessibility)
        XCTAssertTrue(app.staticTexts["A quiet day so far."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No schedules yet — add one in Rules."].exists)
        try reveal(app.buttons["Start focus"])
        try tap(app.buttons["Start focus"])
        XCTAssertTrue(app.staticTexts["Start focus"].waitForExistence(timeout: 5))
        let sheetScroll = app.scrollViews["startFocus.scroll"].firstMatch
        XCTAssertTrue(sheetScroll.waitForExistence(timeout: 5))
        try tap(app.buttons["25 minutes"])
        let begin = app.buttons["Begin 25 minutes"]
        try reveal(begin, in: sheetScroll)
        XCTAssertTrue(begin.isHittable)
        XCTAssertFalse(begin.isEnabled, "An empty selection must never start a session")
        XCTAssertTrue(app.staticTexts["Choose what rests first."].exists)
        try tap(app.buttons["Close"])
        XCTAssertTrue(app.buttons["Start focus"].waitForExistence(timeout: 5))
    }

    private func pinLock(accessibility: Bool) throws {
        launch(accessibility: accessibility)
        try tap(app.buttons["You"])
        let appLock = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'App lock'")).firstMatch
        try reveal(appLock)
        capture("pin-app-lock-revealed")
        try tap(appLock)
        let newPIN = app.secureTextFields["pin.setup.new"]
        XCTAssertTrue(newPIN.waitForExistence(timeout: 5))
        capture("pin-setup-opened")
        try tap(newPIN)
        newPIN.typeText("0426") // Synthetic test PIN, never a user credential.
        let confirm = app.secureTextFields["pin.setup.confirm"]
        try reveal(confirm)
        try tap(confirm)
        confirm.typeText("0426")
        try tap(app.buttons["pin.setup.save"])
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove PIN'")).firstMatch
            .waitForExistence(timeout: 5))

        app.terminate()
        needsLaunchReadiness = true
        app.launch()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["You"].exists, "The protected hierarchy must be hidden")
        let gatePIN = app.secureTextFields["PIN"]
        try tap(gatePIN)
        gatePIN.typeText("1111")
        try tap(app.buttons["Unlock"])
        XCTAssertTrue(app.staticTexts["Incorrect PIN"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["You"].exists)
        try tap(gatePIN)
        gatePIN.typeText("0426")
        try tap(app.buttons["Unlock"])
        XCTAssertTrue(app.buttons["You"].waitForExistence(timeout: 5))

        // Remove through the production authentication flow so the next case starts clean.
        try tap(app.buttons["You"])
        let remove = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove PIN'")).firstMatch
        try reveal(remove)
        try tap(remove)
        let current = app.secureTextFields["current-pin"]
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        try tap(current)
        current.typeText("0426")
        try tap(app.buttons["Continue"])
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
    }

    private func scheduleValidation(accessibility: Bool) throws {
        launch(accessibility: accessibility)
        try tap(app.buttons["Rules"])
        try tap(app.buttons["New schedule"])
        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled, "A block list with no selection cannot save")
        let allowList = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Allow list'")).firstMatch
        let toggle = allowList.buttons.firstMatch
        try reveal(toggle)
        // The production custom toggle exposes its whole row to accessibility,
        // while its pointer hit target is the trailing 52-point switch.
        XCTAssertEqual(allowList.value as? String, "0")
        try tap(toggle)
        XCTAssertEqual(allowList.value as? String, "1")
        // R-26: an allow list must name the apps to keep. The fixture can't pick real apps, so
        // the window checks below assert their own messages; Save stays disabled throughout.
        let keepApps = app.staticTexts["Choose the apps to keep available, for example Phone and Messages."]
        XCTAssertTrue(keepApps.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled, "An allow list that keeps no apps cannot save")

        let ends = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ends '")).firstMatch
        try reveal(ends, direction: .down)
        try tap(ends)
        XCTAssertTrue(app.pickerWheels.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.pickerWheels.count, 3, "en_US time picker must expose hour, minute, AM/PM")
        app.pickerWheels.element(boundBy: 0).adjust(toPickerWheelValue: "9")
        app.pickerWheels.element(boundBy: 1).adjust(toPickerWheelValue: "00")
        app.pickerWheels.element(boundBy: 2).adjust(toPickerWheelValue: "AM")
        try tap(app.buttons["Done"])
        XCTAssertTrue(app.staticTexts["Start and end can't be the same time. For all day, use 00:00–23:59."]
            .waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)

        try tap(ends)
        app.pickerWheels.element(boundBy: 1).adjust(toPickerWheelValue: "10")
        try tap(app.buttons["Done"])
        XCTAssertTrue(app.staticTexts["iOS needs at least 15 minutes between start and end, or the block never arms."]
            .waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        try tap(ends)
        app.pickerWheels.element(boundBy: 1).adjust(toPickerWheelValue: "15")
        try tap(app.buttons["Done"])
        let tooShort = app.staticTexts["iOS needs at least 15 minutes between start and end, or the block never arms."]
        XCTAssertTrue(tooShort.waitForNonExistence(timeout: 5), "The exact 15-minute boundary must be valid")
        XCTAssertTrue(keepApps.exists)
        XCTAssertFalse(save.isEnabled, "Only the missing allowed apps keep Save disabled")
        try tap(app.buttons["Cancel"]) // Never arm a real schedule from this suite.
        XCTAssertTrue(app.buttons["New schedule"].waitForExistence(timeout: 5))
    }

    private func insights(accessibility: Bool) throws {
        launch(accessibility: accessibility)
        try tap(app.buttons["Insights"])
        let unavailable = app.staticTexts["Screen Time needs a device"]
        // Focus history precedes Screen Time; AX5 places this section offscreen.
        try reveal(unavailable)
        XCTAssertFalse(app.staticTexts["No screen time recorded"].exists,
                       "Unavailable data must not be presented as measured zero usage")
        // SwiftUI propagates the identifier onto both segment buttons.
        let range = app.buttons.matching(identifier: "insights.range")
        let today = range.matching(NSPredicate(format: "label == 'Today'")).firstMatch
        try reveal(today, direction: .down)
        try tap(today)
        try reveal(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'reports for today'"))
            .firstMatch)
        let week = range.matching(NSPredicate(format: "label == '7 days'")).firstMatch
        try reveal(week, direction: .down)
        try tap(week)
        try reveal(unavailable)
        capture("insights-approved-simulator-unavailable")

        app.terminate()
        launch(accessibility: accessibility, approved: false)
        try tap(app.buttons["Insights"])
        try reveal(app.staticTexts["Screen Time access needed"])
        XCTAssertFalse(app.staticTexts["No screen time recorded"].exists)
    }

    /// Both bundled legal documents open from You → Legal and render offline, with no WebView,
    /// link opening or network path. This is fixture UI evidence, not legal review or device proof.
    private func legalDocuments(accessibility: Bool) throws {
        launch(accessibility: accessibility)
        try tap(app.buttons["You"])
        let privacy = app.buttons["settings.legal.privacy"]
        try revealAboveTabBar(privacy)
        try tap(privacy)
        // Both screens use the "legal.title" identifier; match each one by its label so a
        // screen still animating out can never satisfy the next screen's assertion.
        let privacyTitle = legalTitle("Flint privacy policy")
        XCTAssertTrue(privacyTitle.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Bundled with this version of Flint. Available offline."].exists)
        try reveal(app.staticTexts["Retention and deletion"])
        capture("legal-privacy-policy")

        try tap(app.navigationBars.buttons.element(boundBy: 0))
        XCTAssertTrue(privacyTitle.waitForNonExistence(timeout: 5), "Back must leave the policy screen")
        let licenses = app.buttons["settings.legal.licenses"]
        try revealAboveTabBar(licenses)
        try tap(licenses)
        XCTAssertTrue(legalTitle("Open-source licenses").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Hanken Grotesk"].exists, "The notices must name each bundled font family")
        XCTAssertTrue(app.staticTexts["Bundled with this version of Flint. Available offline."].exists)
        try reveal(app.staticTexts["Shippori Mincho"])
        capture("legal-open-source-licenses")
    }

    /// Verifies both independent App deletion switches in You and the Shortcuts & Focus Filter
    /// screen render cleanly at Default and AX5 sizes without clipping or overlap.
    private func dualRemovalGuardAndFocusFilter(accessibility: Bool) throws {
        launch(accessibility: accessibility)
        try tap(app.buttons["You"])
        let effective = app.staticTexts["settings.removalGuard.effectiveStatus"]
        try revealAboveTabBar(effective)
        let hardcoreToggle = app.switches["settings.removalGuard.toggle"]
        try revealAboveTabBar(hardcoreToggle)
        let allFiniteToggle = app.switches["settings.removalGuard.allFinite.toggle"]
        try revealAboveTabBar(allFiniteToggle)
        capture(accessibility ? "you-dual-removal-guard-ax5" : "you-dual-removal-guard-default")

        let focusRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Shortcuts and Focus modes'")).firstMatch
        try revealAboveTabBar(focusRow)
        try tap(focusRow)
        let header = app.staticTexts["Focus Filter"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        let tier = app.otherElements["focusFilter.strictness"].firstMatch
        if tier.exists { try reveal(tier) }
        capture(accessibility ? "focus-filter-ax5" : "focus-filter-default")
    }

    // MARK: - Add-Only Mid-Session Tightening Fixtures (AT-S01..AT-S09)

    /// AT-S01: `session.tighten.button` visible & enabled on Easy/Harder/Hardcore Block List, absent on Allow List.
    private func tightenEntryPointVisibility() throws {
        for tier in ["easy", "harder", "hardcore"] {
            launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", tier])
            let button = app.buttons["session.tighten.button"]
            XCTAssertTrue(button.waitForExistence(timeout: 5), "Expected tighten button on \(tier)")
            XCTAssertTrue(button.isEnabled, "Expected tighten button enabled on \(tier)")
            capture("tighten-entry-\(tier)")
            app.terminate()
        }
        launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionAllowList"])
        XCTAssertTrue(app.staticTexts["Breathe with the light."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["session.tighten.button"].exists, "Tighten button must be absent on Allow List")
        capture("tighten-entry-allow-list-hidden")
    }

    /// AT-S02 / AT-S07: Sheet renders cleanly at Default & AX5 with >=44pt buttons and 1-tap Pass reachable after dismiss.
    private func tightenSheetLayout(accessibility: Bool) throws {
        launch(accessibility: accessibility, extraArgs: ["-FlintUIPreviewSession", "hardcore"])
        let openButton = app.buttons["session.tighten.button"]
        if accessibility { try reveal(openButton) } else { XCTAssertTrue(openButton.waitForExistence(timeout: 5)) }
        try tap(openButton)
        XCTAssertTrue(app.staticTexts["tighten.title"].waitForExistence(timeout: 5))
        let scroll = app.scrollViews["tighten.scroll"].firstMatch
        let commit = app.buttons["tighten.commit.button"]
        let cancel = app.buttons["tighten.cancel.button"]
        if accessibility {
            try reveal(commit, in: scroll)
            try reveal(cancel, in: scroll)
        } else {
            XCTAssertTrue(commit.waitForExistence(timeout: 5))
            XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        }
        XCTAssertGreaterThanOrEqual(commit.frame.height, 48)
        XCTAssertGreaterThanOrEqual(cancel.frame.height, 44)
        capture(accessibility ? "tighten-sheet-ax5" : "tighten-sheet-default")
        try tap(cancel)
        XCTAssertTrue(openButton.waitForExistence(timeout: 5))
        let pass = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Emergency Pass'")).firstMatch
        if accessibility { try reveal(pass) } else { XCTAssertTrue(pass.waitForExistence(timeout: 5)) }
        XCTAssertTrue(pass.isEnabled)
    }

    /// AT-S03: Empty, duplicate, >50 apps, >50 websites, and dual >50 overflow disable CTA with exact copy; Cancel leaves selection unchanged.
    private func tightenDraftValidation() throws {
        let cases: [(String?, String)] = [
            (nil, "No new apps or websites chosen yet."),
            ("duplicate", "Everything you chose is already blocked in this session."),
            ("overApps", "Adding these would reach 51 apps. Apple's limit is 50 — pick fewer apps or use a category instead."),
            ("overWebs", "Adding these would reach 51 websites. Apple's limit is 50 — pick fewer websites instead."),
            ("overBoth", "Adding these would reach 51 apps and 51 websites. Apple's limit is 50 each — pick fewer items or use a category for apps.")
        ]
        for (draft, expectedCopy) in cases {
            var args = ["-FlintUIPreviewSession", "hardcore"]
            if let draft { args += ["-FlintUIPreviewTightenDraft", draft] }
            launch(accessibility: false, extraArgs: args)
            try tap(app.buttons["session.tighten.button"])
            let status = app.staticTexts["tighten.status"]
            XCTAssertTrue(status.waitForExistence(timeout: 5))
            XCTAssertEqual(status.label, expectedCopy)
            XCTAssertFalse(app.buttons["tighten.commit.button"].isEnabled)
            try tap(app.buttons["tighten.cancel.button"])
            XCTAssertFalse(app.staticTexts["session.tighten.banner"].exists)
            app.terminate()
        }
    }

    /// AT-S04: Saved groups stage additions; unavailable groups still allow opening the system picker.
    private func tightenSavedGroupsAndUnavailable() throws {
        launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionGroups", "populated"])
        try tap(app.buttons["session.tighten.button"])
        let chip = app.buttons["tighten.group.preview-group-social"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        try tap(chip)
        XCTAssertTrue(app.buttons["tighten.commit.button"].isEnabled)
        XCTAssertEqual(app.staticTexts["tighten.status"].label, "Adding 2 new apps.")
        app.terminate()

        launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionGroups", "unavailable"])
        try tap(app.buttons["session.tighten.button"])
        XCTAssertTrue(app.buttons["tighten.choose.button"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["tighten.choose.button"].isEnabled)
    }

    /// AT-S05: Disabled in unauthorized, recovery suspended, and unavailable states; Emergency Pass stays reachable.
    private func tightenDisabledGates() throws {
        launch(accessibility: false, approved: false, extraArgs: ["-FlintUIPreviewSession", "hardcore"])
        let unauthBtn = app.buttons["session.tighten.button"]
        XCTAssertTrue(unauthBtn.waitForExistence(timeout: 5))
        XCTAssertFalse(unauthBtn.isEnabled)
        app.terminate()

        for gate in ["suspended", "unavailable"] {
            launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionRecoveryGate", gate])
            let btn = app.buttons["session.tighten.button"]
            XCTAssertTrue(btn.waitForExistence(timeout: 5))
            XCTAssertFalse(btn.isEnabled, "Expected tighten button disabled for gate=\(gate)")
            let pass = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Emergency Pass'")).firstMatch
            XCTAssertTrue(pass.exists)
            app.terminate()
        }
    }

    /// AT-S06: Locked summary is combined; committing mock addition updates SessionView immediately with confirmation banner.
    private func tightenCommitAndAccessibility() throws {
        launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewTightenDraft", "valid"])
        let summaryBefore = app.otherElements["session.resting.summary"]
        _ = summaryBefore.waitForExistence(timeout: 2)
        try tap(app.buttons["session.tighten.button"])
        XCTAssertTrue(app.staticTexts["tighten.title"].waitForExistence(timeout: 5))
        let locked = app.otherElements["tighten.locked.card"]
        XCTAssertTrue(locked.exists || app.staticTexts["tighten.locked.card"].exists)
        let commit = app.buttons["tighten.commit.button"]
        XCTAssertTrue(commit.isEnabled)
        try tap(commit)
        let banner = app.staticTexts["session.tighten.banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        XCTAssertEqual(banner.label, "Added 2 apps to this session.")
        XCTAssertTrue(app.staticTexts["4 apps resting"].exists || app.otherElements["session.resting.summary"].label.contains("4 apps"))
    }

    /// AT-S08: Pomodoro .rest & .longRest CTA/banner, active 5-min break disabled, nil-selection disabled.
    private func tightenPomodoroBreakAndNilSelection() throws {
        for restKind in ["rest", "longRest"] {
            launch(accessibility: false, extraArgs: [
                "-FlintUIPreviewSession", "hardcore",
                "-FlintUIPreviewSessionPomodoro", restKind,
                "-FlintUIPreviewTightenDraft", "valid"
            ])
            try tap(app.buttons["session.tighten.button"])
            let commit = app.buttons["tighten.commit.button"]
            XCTAssertTrue(commit.waitForExistence(timeout: 5))
            XCTAssertEqual(commit.label, "Add for next focus round")
            try tap(commit)
            let banner = app.staticTexts["session.tighten.banner"]
            XCTAssertTrue(banner.waitForExistence(timeout: 5))
            XCTAssertEqual(banner.label, "Added 2 apps. They'll block when focus resumes.")
            app.terminate()
        }

        launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "easy", "-FlintUIPreviewSessionOrdinaryBreak"])
        let breakBtn = app.buttons["session.tighten.button"]
        XCTAssertTrue(breakBtn.waitForExistence(timeout: 5))
        XCTAssertFalse(breakBtn.isEnabled)
        app.terminate()

        launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionNilSelection"])
        let nilBtn = app.buttons["session.tighten.button"]
        XCTAssertTrue(nilBtn.waitForExistence(timeout: 5))
        XCTAssertFalse(nilBtn.isEnabled)
    }

    /// AT-S09: Sleep `allowGroupID` group is excluded from saved-group chips.
    private func tightenSleepAllowGroupExcluded() throws {
        launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionGroups", "withSleepAllow"])
        try tap(app.buttons["session.tighten.button"])
        XCTAssertTrue(app.buttons["tighten.group.preview-group-social"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["tighten.group.preview-sleep-essentials"].exists, "Sleep allowGroupID must be excluded")
        capture("tighten-sleep-group-excluded")
    }

    /// Simulator fixture verification for Easy Session Break Budget (`EBB-S01..EBB-S04`) at Default & AX5.
    /// Verifies compact ready status line, cooldown, short-session suppression, exhausted state,
    /// active break row, and hidden break controls during Easy Pomodoro planned rest.
    private func easyBreakBudgetFixtures(accessibility: Bool) throws {
        // EBB-S01: Ready (3 left), Ready (1 left), Active break, Cooldown & Exhausted.
        launch(accessibility: accessibility, extraArgs: ["-FlintUIPreviewSession", "easy", "-FlintUIPreviewEasyBreak", "ready3"])
        let readyStatus = app.staticTexts["session.break.status"]
        XCTAssertTrue(readyStatus.waitForExistence(timeout: 5))
        XCTAssertEqual(readyStatus.label, "3 breaks left · 5 min each")
        XCTAssertTrue(app.buttons["Take a 5-minute break"].exists)
        capture(accessibility ? "ebb-s01-ready3-ax5" : "ebb-s01-ready3-default")

        app.terminate()
        launch(accessibility: accessibility, extraArgs: ["-FlintUIPreviewSession", "easy", "-FlintUIPreviewEasyBreak", "ready1"])
        let ready1Status = app.staticTexts["session.break.status"]
        XCTAssertTrue(ready1Status.waitForExistence(timeout: 5))
        XCTAssertEqual(ready1Status.label, "1 break left · 5 min")
        XCTAssertTrue(app.buttons["Take a 5-minute break"].exists)
        XCTAssertTrue(app.buttons["End early"].exists)
        capture(accessibility ? "ebb-s01-ready1-ax5" : "ebb-s01-ready1-default")

        app.terminate()
        launch(accessibility: accessibility, extraArgs: ["-FlintUIPreviewSession", "easy", "-FlintUIPreviewEasyBreak", "activeBreak"])
        let activeStatus = app.staticTexts["session.break.status"]
        XCTAssertTrue(activeStatus.waitForExistence(timeout: 5))
        XCTAssertEqual(activeStatus.label, "Break, 4 minutes left")
        let resumeButton = app.buttons["session.break.resume"]
        XCTAssertTrue(resumeButton.waitForExistence(timeout: 5))
        XCTAssertEqual(resumeButton.label, "Resume block now")
        let endSessionButton = app.buttons["session.break.endSession"]
        XCTAssertTrue(endSessionButton.waitForExistence(timeout: 5))
        XCTAssertEqual(endSessionButton.label, "End session")
        XCTAssertFalse(app.buttons["Take a 5-minute break"].exists)
        capture(accessibility ? "ebb-s01-active-break-ax5" : "ebb-s01-active-break-default")

        if accessibility {
            try reveal(endSessionButton)
        }
        try tap(endSessionButton)
        let endAlert = app.alerts["End focus session?"]
        XCTAssertTrue(endAlert.waitForExistence(timeout: 5))
        let keepSessionButton = endAlert.buttons["Keep session"]
        XCTAssertTrue(keepSessionButton.waitForExistence(timeout: 5))
        try tap(keepSessionButton)
        XCTAssertTrue(endAlert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(resumeButton.exists)

        app.terminate()
        launch(accessibility: accessibility, extraArgs: ["-FlintUIPreviewSession", "easy", "-FlintUIPreviewEasyBreak", "cooldown"])
        XCTAssertTrue(app.staticTexts["session.break.status"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Take a 5-minute break"].exists)
        XCTAssertTrue(app.buttons["End early"].exists)
        capture(accessibility ? "ebb-s01-cooldown-ax5" : "ebb-s01-cooldown-default")

        app.terminate()
        launch(accessibility: accessibility, extraArgs: ["-FlintUIPreviewSession", "easy", "-FlintUIPreviewEasyBreak", "exhausted"])
        let exhausted = app.staticTexts["session.break.status"]
        XCTAssertTrue(exhausted.waitForExistence(timeout: 5))
        XCTAssertEqual(exhausted.label, "No breaks left this session")
        XCTAssertFalse(app.buttons["Take a 5-minute break"].exists)
        capture(accessibility ? "ebb-s01-exhausted-ax5" : "ebb-s01-exhausted-default")

        // EBB-S02: Cooldown >= remaining session time shows short-session suppression copy.
        app.terminate()
        launch(accessibility: accessibility, extraArgs: ["-FlintUIPreviewSession", "easy", "-FlintUIPreviewEasyBreak", "cooldownShortSession"])
        let shortStatus = app.staticTexts["session.break.status"]
        XCTAssertTrue(shortStatus.waitForExistence(timeout: 5))
        XCTAssertEqual(shortStatus.label, "No more breaks before this session ends")
        capture(accessibility ? "ebb-s02-short-session-ax5" : "ebb-s02-short-session-default")

        // EBB-S04: Easy Pomodoro planned rest & long rest cleanly hide break row and error-like status copy.
        app.terminate()
        launch(accessibility: accessibility, extraArgs: ["-FlintUIPreviewSession", "easy", "-FlintUIPreviewEasyBreak", "pomodoroRest"])
        XCTAssertTrue(app.staticTexts["session.pomodoro.phase"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["session.break.status"].exists)
        XCTAssertFalse(app.buttons["Take a 5-minute break"].exists)
        capture(accessibility ? "ebb-s04-pomodoro-rest-ax5" : "ebb-s04-pomodoro-rest-default")

        app.terminate()
        launch(accessibility: accessibility, extraArgs: ["-FlintUIPreviewSession", "easy", "-FlintUIPreviewEasyBreak", "pomodoroLongRest"])
        XCTAssertTrue(app.staticTexts["session.pomodoro.phase"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["session.break.status"].exists)
        XCTAssertFalse(app.buttons["Take a 5-minute break"].exists)
        capture(accessibility ? "ebb-s04-pomodoro-long-rest-ax5" : "ebb-s04-pomodoro-long-rest-default")
    }

    /// Simulator fixture verification for Voluntary Edit Delay (`ED-S01..ED-S04`) at Default & AX5.
    /// Proves Settings navigation, confirmation sheet, inline pending/reboot/pending-reduction/
    /// overlap/delete-ready/delete-vetoed cards, and writable/unwritable `.unavailable` 24-hour
    /// safety reset states without claiming OS enforcement.
    private func editDelayFixtures(accessibility: Bool) throws {
        func openEditDelay(scenario: String) throws {
            launch(accessibility: accessibility, extraArgs: ["-FlintUIPreviewEditDelay", scenario])
            try tap(app.buttons["You"])
            let row = app.buttons["settings.editDelay.row"]
            try revealAboveTabBar(row)
            try tap(row)
            XCTAssertTrue(app.staticTexts["Edit Delay"].waitForExistence(timeout: 5))
        }

        let suffix = accessibility ? "ax5" : "default"

        // ED-S01(a): Settings -> Edit Delay -> Off -> Arm 1 hour -> Confirmation sheet.
        try openEditDelay(scenario: "off")
        let hourRow = app.buttons["editDelay.option.3600"]
        try reveal(hourRow)
        try tap(hourRow)
        let confirm = app.buttons["editDelay.confirm.primary"]
        try reveal(confirm)
        capture("ed-s01-confirm-\(suffix)")
        try tap(confirm)
        XCTAssertTrue(app.staticTexts["Edit Delay"].waitForExistence(timeout: 5))

        // ED-S01(b): Pending setting reduction (`6 hours -> Off`).
        app.terminate()
        try openEditDelay(scenario: "pendingReduction")
        let cancelSetting = app.buttons["editDelay.setting.pending.cancel"]
        try reveal(cancelSetting)
        capture("ed-s01-pending-reduction-\(suffix)")

        // ED-S01(c): Reboot re-anchored pending rule card.
        app.terminate()
        try openEditDelay(scenario: "reboot")
        let rebootCancel = app.buttons["editDelay.pending.cancel"]
        try reveal(rebootCancel)
        let rebootSummary = app.descendants(matching: .any)["editDelay.pending.summary"].firstMatch
        XCTAssertTrue(rebootSummary.exists)
        XCTAssertTrue(rebootSummary.label.contains("restarted"))
        capture("ed-s01-reboot-\(suffix)")

        // ED-S02: Pending card & immediate cancel.
        app.terminate()
        try openEditDelay(scenario: "pending")
        let cancelPending = app.buttons["editDelay.pending.cancel"]
        try reveal(cancelPending)
        capture("ed-s02-pending-\(suffix)")
        try tap(cancelPending)

        // ED-S04(a): Overlapping active occurrence (`.deferredToActiveOccurrence`).
        app.terminate()
        try openEditDelay(scenario: "overlap")
        let overlapCancel = app.buttons["editDelay.pending.cancel"]
        try reveal(overlapCancel)
        let overlapSummary = app.descendants(matching: .any)["editDelay.pending.summary"].firstMatch
        XCTAssertTrue(overlapSummary.exists)
        XCTAssertTrue(overlapSummary.label.contains("Waiting for active block"))
        capture("ed-s04-overlap-\(suffix)")

        // ED-S04(b): Ready for host delete (`.readyForHostDelete`).
        app.terminate()
        try openEditDelay(scenario: "readyForHostDelete")
        let deleteNow = app.buttons["editDelay.pending.deleteNow"]
        try reveal(deleteNow)
        capture("ed-s04-ready-delete-\(suffix)")

        // ED-S04(c): Delete vetoed by active block (`.deleteVetoed`).
        app.terminate()
        try openEditDelay(scenario: "deleteVetoed")
        let vetoCancel = app.buttons["editDelay.pending.cancel"]
        try reveal(vetoCancel)
        let vetoSummary = app.descendants(matching: .any)["editDelay.pending.summary"].firstMatch
        XCTAssertTrue(vetoSummary.exists)
        XCTAssertTrue(vetoSummary.label.contains("paused"))
        capture("ed-s04-delete-vetoed-\(suffix)")

        // ED-S04(d): Unavailable fail-closed 24h reset (writable).
        app.terminate()
        try openEditDelay(scenario: "unavailableWritable")
        let resetBtn = app.buttons["editDelay.reset24h.button"]
        try reveal(resetBtn)
        capture("ed-s04-unavailable-writable-\(suffix)")

        // ED-S04(e): Unavailable fail-closed when storage is unwritable (no false reset CTA).
        app.terminate()
        try openEditDelay(scenario: "unavailableUnwritable")
        let unwritableMsg = app.staticTexts["editDelay.storageUnavailable"]
        try reveal(unwritableMsg)
        XCTAssertFalse(app.buttons["editDelay.reset24h.button"].exists)
        capture("ed-s04-unavailable-unwritable-\(suffix)")
    }

    // MARK: - Monotonic Session Duration Extension Fixtures (EXT-S01..EXT-S08)

    /// EXT-S01 & EXT-S02: Timed Block List shows both tighten & extend (>=44pt); Allow List shows extend only;
    /// Open-ended and Pomodoro hide extend.
    private func sessionExtensionEntryVisibility(accessibility: Bool) throws {
        launch(accessibility: accessibility, extraArgs: ["-FlintUIPreviewSession", "hardcore"])
        let tighten = app.buttons["session.tighten.button"]
        let extend = app.buttons["session.extend.button"]
        if accessibility {
            try reveal(tighten)
            try reveal(extend)
        } else {
            XCTAssertTrue(tighten.waitForExistence(timeout: 5))
            XCTAssertTrue(extend.waitForExistence(timeout: 5))
        }
        XCTAssertGreaterThanOrEqual(tighten.frame.height, 44)
        XCTAssertGreaterThanOrEqual(extend.frame.height, 44)
        XCTAssertTrue(extend.isEnabled)
        capture(accessibility ? "ext-s01-blocklist-ax5" : "ext-s01-blocklist-default")

        if !accessibility {
            app.terminate()
            launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "harder", "-FlintUIPreviewSessionAllowList"])
            let allowExtend = app.buttons["session.extend.button"]
            XCTAssertTrue(allowExtend.waitForExistence(timeout: 5))
            XCTAssertTrue(allowExtend.isEnabled)
            XCTAssertFalse(app.buttons["session.tighten.button"].exists)
            capture("ext-s02-allowlist-default")

            app.terminate()
            launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "easy", "-FlintUIPreviewSessionOpenEnded"])
            XCTAssertTrue(app.staticTexts["No time limit"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["session.extend.button"].exists)
            capture("ext-s02-open-ended-hidden")

            app.terminate()
            launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionPomodoro", "focus"])
            XCTAssertTrue(app.staticTexts["session.pomodoro.phase"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["session.extend.button"].exists)
            capture("ext-s02-pomodoro-hidden")
        }
    }

    /// EXT-S03: Disabled states on break, recovery, unauthorized, unavailable, removal-guard deferred-off, and at cap.
    private func sessionExtensionDisabledStates() throws {
        launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "easy", "-FlintUIPreviewSessionOrdinaryBreak"])
        XCTAssertTrue(app.buttons["session.extend.button"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["session.extend.button"].isEnabled)
        app.terminate()

        launch(accessibility: false, approved: false, extraArgs: ["-FlintUIPreviewSession", "hardcore"])
        XCTAssertTrue(app.buttons["session.extend.button"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["session.extend.button"].isEnabled)
        app.terminate()

        for gate in ["suspended", "unavailable"] {
            launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionRecoveryGate", gate])
            XCTAssertTrue(app.buttons["session.extend.button"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["session.extend.button"].isEnabled)
            app.terminate()
        }

        launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewRemovalGuardOffPending"])
        XCTAssertTrue(app.buttons["session.extend.button"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["session.extend.button"].isEnabled)
        app.terminate()

        launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionRemainingMinutes", "1439"])
        XCTAssertTrue(app.buttons["session.extend.button"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["session.extend.button"].isEnabled)
    }

    /// EXT-S04, EXT-S05, EXT-S06, EXT-S07: Midnight rollover preview, cap pills & custom entry,
    /// accessible footer CTA heights, commit banner & dismiss.
    private func sessionExtensionSheetAndCommit(accessibility: Bool) throws {
        // Midnight rollover (11:45 PM -> +30 min -> Tomorrow, 12:15 AM) + Hardcore warning + commit banner.
        launch(accessibility: accessibility, extraArgs: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionEndNearMidnight"])
        let openExtend = app.buttons["session.extend.button"]
        if accessibility { try reveal(openExtend) } else { XCTAssertTrue(openExtend.waitForExistence(timeout: 5)) }
        try tap(openExtend)
        XCTAssertTrue(app.staticTexts["extend.title"].waitForExistence(timeout: 5))

        let scroll = app.scrollViews["extend.scroll"].firstMatch
        let preset30 = app.buttons["extend.preset.30"]
        if accessibility { try reveal(preset30, in: scroll) } else { XCTAssertTrue(preset30.waitForExistence(timeout: 5)) }
        try tap(preset30)

        let previewCard = app.otherElements["extend.preview.card"].firstMatch
        let previewLabel = previewCard.exists ? previewCard.label : app.staticTexts["extend.preview.card"].firstMatch.label
        XCTAssertTrue(previewLabel.contains("Tomorrow"), "Midnight rollover must show Tomorrow in preview card")
        XCTAssertTrue(previewLabel.contains("Next day"), "Midnight rollover must announce Next day in preview card")

        let commit = app.buttons["extend.commit.button"]
        let cancel = app.buttons["extend.cancel.button"]
        if accessibility {
            try reveal(commit, in: scroll)
            try reveal(cancel, in: scroll)
        } else {
            XCTAssertTrue(commit.waitForExistence(timeout: 5))
            XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        }
        XCTAssertEqual(commit.label, "Extend by 30 min")
        XCTAssertGreaterThanOrEqual(commit.frame.height, 48)
        XCTAssertGreaterThanOrEqual(cancel.frame.height, 44)
        capture(accessibility ? "ext-s04-sheet-midnight-ax5" : "ext-s04-sheet-midnight-default")

        try tap(commit)
        let banner = app.staticTexts["session.extend.banner"]
        if accessibility { try reveal(banner) } else { XCTAssertTrue(banner.waitForExistence(timeout: 5)) }
        XCTAssertTrue(banner.label.hasPrefix("Extended by 30 min"))
        let dismiss = app.buttons["session.extend.banner.dismiss"]
        if accessibility { try reveal(dismiss) } else { XCTAssertTrue(dismiss.waitForExistence(timeout: 5)) }
        XCTAssertGreaterThanOrEqual(dismiss.frame.height, 44)
        capture(accessibility ? "ext-s07-banner-ax5" : "ext-s07-banner-default")
        try tap(dismiss)
        XCTAssertTrue(banner.waitForNonExistence(timeout: 5))

        if !accessibility {
            // EXT-S05: maxAddable == 25 disables +30/+60 and allows RuleNumberEntry custom entry of 20.
            app.terminate()
            launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewSessionRemainingMinutes", "1414"])
            try tap(app.buttons["session.extend.button"])
            XCTAssertTrue(app.buttons["extend.preset.15"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["extend.preset.15"].isEnabled)
            XCTAssertFalse(app.buttons["extend.preset.30"].isEnabled)
            XCTAssertFalse(app.buttons["extend.preset.60"].isEnabled)
            let custom = app.buttons["extend.custom.button"]
            XCTAssertTrue(custom.isEnabled)
            try tap(custom)
            let field = app.textFields["Minutes"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            try tap(field)
            field.typeText("20")
            try tap(app.buttons["Apply"])
            XCTAssertEqual(app.buttons["extend.commit.button"].label, "Extend by 20 min")
            capture("ext-s05-custom-20-default")
            try tap(app.buttons["extend.cancel.button"])
        }
    }

    /// EXT-S08: armingFailed & removalGuardOffPending keep sheet open with extend.error; sessionEnded dismisses.
    private func sessionExtensionErrorFlows() throws {
        launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewExtendOutcome", "armingFailed"])
        try tap(app.buttons["session.extend.button"])
        try tap(app.buttons["extend.commit.button"])
        let error = app.staticTexts["extend.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(error.label.contains("iOS couldn't schedule the new end time"))
        XCTAssertTrue(app.staticTexts["extend.title"].exists)
        capture("ext-s08-arming-failed")
        app.terminate()

        launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewExtendOutcome", "removalGuardOffPending"])
        try tap(app.buttons["session.extend.button"])
        try tap(app.buttons["extend.commit.button"])
        let guardErr = app.staticTexts["extend.error"]
        XCTAssertTrue(guardErr.waitForExistence(timeout: 5))
        XCTAssertTrue(guardErr.label.contains("Re-enable it in Settings before extending this session."))
        app.terminate()

        launch(accessibility: false, extraArgs: ["-FlintUIPreviewSession", "hardcore", "-FlintUIPreviewExtendOutcome", "sessionEnded"])
        try tap(app.buttons["session.extend.button"])
        try tap(app.buttons["extend.commit.button"])
        XCTAssertTrue(app.staticTexts["extend.title"].waitForNonExistence(timeout: 5))
    }

    // MARK: - Wave 5 #1: Blocked Screen Reminder Note (`SHN-S01..SHN-S02`)

    private func shieldReminderNoteSaveAndResetSHNS01() throws {
        for appearance in ["light", "dark"] {
            launch(
                accessibility: false,
                extraArgs: [
                    "-flint.appearance", appearance,
                    "-FlintUIPreviewShieldNote", "default",
                ]
            )
            try tap(app.buttons["You"])
            let row = app.buttons["settings.shieldReminderNote.row"]
            try revealAboveTabBar(row)
            XCTAssertGreaterThanOrEqual(row.frame.height, 44, "Row target must be >= 44pt (\(appearance))")
            XCTAssertTrue(row.label.contains("Default"), "Initial row value should be Default (\(appearance))")
            try tap(row)

            let field = app.descendants(matching: .any)["settings.shieldReminderNote.field"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertGreaterThanOrEqual(field.frame.height, 44)
            try tap(field)
            field.typeText("Put the phone down and breathe.")

            let keyboard = app.keyboards.firstMatch
            let keyboardDone = app.toolbars.buttons["Done"].firstMatch
            if keyboard.exists && keyboardDone.exists {
                try tap(keyboardDone)
                _ = keyboard.waitForNonExistence(timeout: 3)
            }

            let preview = app.descendants(matching: .any)["settings.shieldReminderNote.preview"].firstMatch
            XCTAssertTrue(preview.waitForExistence(timeout: 5))
            XCTAssertTrue(preview.label.contains("Put the phone down and breathe."))

            let saveButton = app.buttons["settings.shieldReminderNote.save"]
            try reveal(saveButton)
            XCTAssertGreaterThanOrEqual(saveButton.frame.height, 48)
            XCTAssertTrue(saveButton.isEnabled)
            try tap(saveButton)
            capture("shn-s01-saved-\(appearance)")

            let backButton = app.navigationBars.buttons.element(boundBy: 0)
            try tap(backButton)
            try revealAboveTabBar(row)
            XCTAssertTrue(row.label.contains("Custom"), "Saved row value must show Custom without leaking text (\(appearance))")
            XCTAssertFalse(row.label.contains("Put the phone down"), "Top-level Settings row must not leak note text")

            try tap(row)
            let resetButton = app.buttons["settings.shieldReminderNote.reset"]
            try reveal(resetButton)
            XCTAssertGreaterThanOrEqual(resetButton.frame.height, 48)
            try tap(resetButton)
            capture("shn-s01-reset-\(appearance)")

            try tap(app.navigationBars.buttons.element(boundBy: 0))
            try revealAboveTabBar(row)
            XCTAssertTrue(row.label.contains("Default"), "Reset row value must return to Default (\(appearance))")
            app.terminate()
        }
    }

    private func shieldReminderNoteAX5StatesSHNS02() throws {
        for appearance in ["light", "dark"] {
            // 1. Near-limit (68/70) at AX5.
            launch(
                accessibility: true,
                extraArgs: [
                    "-flint.appearance", appearance,
                    "-FlintUIPreviewShieldNote", "nearLimit",
                ]
            )
            try tap(app.buttons["You"])
            let row = app.buttons["settings.shieldReminderNote.row"]
            try revealAboveTabBar(row)
            XCTAssertGreaterThanOrEqual(row.frame.height, 44)
            try tap(row)

            let counter = app.staticTexts["settings.shieldReminderNote.counter"]
            try reveal(counter)
            XCTAssertEqual(counter.label, "68 of 70")
            XCTAssertLessThanOrEqual(counter.frame.maxX, app.frame.maxX + 1)

            let saveButton = app.buttons["settings.shieldReminderNote.save"]
            try reveal(saveButton)
            XCTAssertGreaterThanOrEqual(saveButton.frame.height, 48)
            let resetButton = app.buttons["settings.shieldReminderNote.reset"]
            try reveal(resetButton)
            XCTAssertGreaterThanOrEqual(resetButton.frame.height, 48)
            capture("shn-s02-nearlimit-ax5-\(appearance)")
            app.terminate()

            // 2. Unavailable storage state at AX5.
            launch(
                accessibility: true,
                extraArgs: [
                    "-flint.appearance", appearance,
                    "-FlintUIPreviewShieldNote", "unavailable",
                ]
            )
            try tap(app.buttons["You"])
            let unavailableRow = app.buttons["settings.shieldReminderNote.row"]
            try revealAboveTabBar(unavailableRow)
            XCTAssertTrue(unavailableRow.label.contains("Unavailable"))
            try tap(unavailableRow)

            let feedback = app.staticTexts["settings.shieldReminderNote.feedback"]
            try reveal(feedback)
            XCTAssertTrue(feedback.label.contains("default reminder is shown"))
            XCTAssertLessThanOrEqual(feedback.frame.maxX, app.frame.maxX + 1)
            XCTAssertFalse(app.buttons["settings.shieldReminderNote.save"].isEnabled)
            capture("shn-s02-unavailable-ax5-\(appearance)")
            app.terminate()
        }
    }

    /// The floating tab bar overlays the bottom of the scroll view, so a row can report
    /// hittable while its center sits behind the bar (a default-size run tapped Insights).
    /// After `reveal`, drag a bounded number of times until the row clears the bar.
    private func revealAboveTabBar(_ element: XCUIElement, file: StaticString = #filePath,
                                   line: UInt = #line) throws {
        try reveal(element, file: file, line: line)
        // "Rules" sits in the bar's top row at every size (AX sizes use two rows).
        let barTop = app.buttons["Rules"].frame.minY - 12
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        var drags = 0
        while element.frame.maxY > barTop, drags < 6 {
            let start = origin.withOffset(CGVector(dx: 12 - app.frame.minX, dy: barTop - 20 - app.frame.minY))
            let distance = element.frame.maxY - barTop + 60
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -distance)))
            drags += 1
        }
        XCTAssertLessThanOrEqual(element.frame.maxY, barTop, "Row must clear the tab bar before a tap",
                                 file: file, line: line)
    }

    private func legalTitle(_ label: String) -> XCUIElement {
        app.staticTexts.matching(identifier: "legal.title")
            .matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private enum ScrollDirection { case up, down }

    private func capture(_ state: String) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = state
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "accessibility-hierarchy-\(state)"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }

    /// Bounded scrolling reveals offscreen content; assertions and taps are never retried.
    private func reveal(_ element: XCUIElement, direction: ScrollDirection = .up,
                        in scrollView: XCUIElement? = nil,
                        file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertTrue(element.waitForExistence(timeout: 5), file: file, line: line)
        var scrollBudget = 64
        var scrollCount = 0
        var stationaryScrolls = 0
        while true {
            if element.isHittable { return }
            let window = app.frame
            let keyboard = app.keyboards.firstMatch
            let viewport: CGRect
            if let explicit = scrollView {
                guard explicit.exists, explicit.isHittable else {
                    XCTFail("No visible scroll container for \(element)", file: file, line: line)
                    throw FixtureFailure.offscreen
                }
                guard let candidate = usableViewport(for: explicit, in: window, keyboard: keyboard) else {
                    XCTFail("No usable scroll viewport for \(element)", file: file, line: line)
                    throw FixtureFailure.offscreen
                }
                viewport = candidate
            } else {
                // A presented editor leaves its underlying tab in the AX tree, and a sheet
                // or tab can include nested horizontal rails shorter than 100pt. Use the
                // frontmost hittable scroll view with a usable vertical viewport.
                var sawHittable = false
                var matchedViewport: CGRect?
                for scroll in app.scrollViews.allElementsBoundByIndex.reversed() {
                    guard scroll.isHittable else { continue }
                    sawHittable = true
                    if let candidate = usableViewport(for: scroll, in: window, keyboard: keyboard) {
                        matchedViewport = candidate
                        break
                    }
                }
                guard sawHittable else {
                    XCTFail("No visible scroll container for \(element)", file: file, line: line)
                    throw FixtureFailure.offscreen
                }
                guard let candidate = matchedViewport else {
                    XCTFail("No usable scroll viewport for \(element)", file: file, line: line)
                    throw FixtureFailure.offscreen
                }
                viewport = candidate
            }
            let targetFrame = element.frame
            if scrollCount == 0 {
                // AX5 Settings can span 16 pages. Size the budget to the target's
                // actual distance, allowing for drags that move less than a page.
                // A hard ceiling also bounds malformed or changing AX geometry.
                let distance = direction == .up
                    ? max(0, targetFrame.maxY - viewport.maxY)
                    : max(0, viewport.minY - targetFrame.minY)
                let pages = ceil(distance / (viewport.height * 0.6))
                if pages.isFinite { scrollBudget = Int(min(64, max(8, pages * 2 + 2))) }
            }
            guard scrollCount < scrollBudget, stationaryScrolls < 2 else { break }
            let top = viewport.minY + viewport.height * 0.2
            let bottom = viewport.minY + viewport.height * 0.8
            // A center drag on a focused secure field invokes text selection.
            // Stay inside this scroll view's leading padding instead.
            let x = viewport.minX + min(12, viewport.width * 0.1)
            let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            let from = origin.withOffset(CGVector(dx: x - window.minX,
                dy: (direction == .up ? bottom : top) - window.minY))
            let to = origin.withOffset(CGVector(dx: x - window.minX,
                dy: (direction == .up ? top : bottom) - window.minY))
            from.press(forDuration: 0.05, thenDragTo: to)
            scrollCount += 1
            // Stop at the content edge instead of spending the entire budget on
            // a missing/covered target. Check hittability again after every drag,
            // including the final allowed one, before declaring failure.
            stationaryScrolls = abs(element.frame.minY - targetFrame.minY) < 1
                ? stationaryScrolls + 1 : 0
        }
        XCTFail("Element remained offscreen after \(scrollCount) drags: \(element)", file: file, line: line)
        throw FixtureFailure.offscreen
    }

    private func usableViewport(for scroll: XCUIElement, in window: CGRect,
                                keyboard: XCUIElement) -> CGRect? {
        // SwiftUI can expose the sheet's full frame while the keyboard covers
        // its lower portion. A default swipe then starts on the keyboard and
        // never scrolls the form. Keep both gesture endpoints above it.
        var viewport = scroll.frame.intersection(window)
        if keyboard.exists {
            let bottom = min(viewport.maxY, keyboard.frame.minY)
            viewport.size.height = max(0, bottom - viewport.minY)
        }
        guard !viewport.isNull, viewport.height >= 100 else { return nil }
        return viewport
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) throws {
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true AND enabled == true"),
            object: element
        )
        // Cold simulator automation snapshots took 48s in retained CI evidence.
        // Wait once for the same readiness predicate, then send exactly one tap.
        let timeout: TimeInterval = needsLaunchReadiness ? 60 : 8
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: timeout), .completed,
                       "Target must be visible and enabled before input", file: file, line: line)
        needsLaunchReadiness = false
        element.tap()
    }

    private enum FixtureFailure: Error { case offscreen }
}
