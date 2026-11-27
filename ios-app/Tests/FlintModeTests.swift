import Foundation
import XCTest
@testable import FlintCore

final class FlintModeTests: XCTestCase {

    // MARK: - Built-in templates

    func testBuiltInTemplatesHaveExactIdsNamesAndDurations() {
        let templates = FlintMode.builtInTemplates
        XCTAssertEqual(templates.count, 6)

        let expected: [(templateId: String, modeId: String, name: String, duration: Int)] = [
            ("study", "mode_study", "Study", 120),
            ("work", "mode_work", "Work", 90),
            ("gym", "mode_gym", "Gym", 60),
            ("sleep", "mode_sleep", "Sleep", 480),
            ("reading", "mode_reading", "Reading", 45),
            ("detox", "mode_detox", "Digital Detox", 120),
        ]

        for (index, item) in expected.enumerated() {
            let template = templates[index]
            XCTAssertEqual(template.templateId, item.templateId)
            XCTAssertEqual(template.modeId, item.modeId)
            XCTAssertEqual(template.name, item.name)
            XCTAssertEqual(template.defaultDurationMinutes, item.duration)
            XCTAssertEqual(template.breakLevel, .easy)
        }
    }

    func testBuiltInStableIds() {
        XCTAssertEqual(FlintMode.BuiltInID.study, "mode_study")
        XCTAssertEqual(FlintMode.BuiltInID.work, "mode_work")
        XCTAssertEqual(FlintMode.BuiltInID.gym, "mode_gym")
        XCTAssertEqual(FlintMode.BuiltInID.sleep, "mode_sleep")
        XCTAssertEqual(FlintMode.BuiltInID.reading, "mode_reading")
        XCTAssertEqual(FlintMode.BuiltInID.digitalDetox, "mode_detox")
        XCTAssertEqual(FlintMode.BuiltInID.all, [
            "mode_study", "mode_work", "mode_gym", "mode_sleep", "mode_reading", "mode_detox",
        ])
    }

    func testBuiltInTemplateAccessIsStable() {
        let first = FlintMode.builtInTemplates
        let second = FlintMode.builtInTemplates
        XCTAssertEqual(first, second)
        XCTAssertEqual(FlintMode.builtInTemplate(forModeId: "mode_study"), first[0])
        XCTAssertEqual(FlintMode.builtInTemplate(forTemplateId: "detox")?.modeId, "mode_detox")
    }

    // MARK: - Custom identity

    func testCustomIdGenerationIsStableAndUnique() {
        let uuid = UUID(uuidString: "12345678-1234-1234-1234-1234567890AB")!
        let id = FlintMode.generateCustomId(uuid: uuid)
        XCTAssertEqual(id, "mode.custom.12345678-1234-1234-1234-1234567890ab")
        XCTAssertEqual(FlintMode.generateCustomId(uuid: uuid), id)

        let other = FlintMode.generateCustomId(uuid: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!)
        XCTAssertNotEqual(id, other)
        XCTAssertTrue(FlintMode.isValidCustomId(id))
        XCTAssertTrue(FlintMode.isValidCustomId(other))
    }

    func testCustomIdGenerationProducesUniqueIdsByDefault() {
        let ids = (0..<64).map { _ in FlintMode.generateCustomId() }
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertTrue(ids.allSatisfy { FlintMode.isValidCustomId($0) })
    }

    func testRenameDoesNotChangeIdentity() {
        var mode = FlintMode(
            id: FlintMode.generateCustomId(uuid: UUID(uuidString: "12345678-1234-1234-1234-1234567890AB")!),
            name: "Morning Focus",
            durationMinutes: 60,
            appGroupId: "group-1",
            breakLevel: .easy,
            kind: .custom,
            templateId: nil,
            createdAtMs: 1,
            updatedAtMs: 1
        )
        let originalId = mode.id
        let originalKind = mode.kind
        let originalTemplateId = mode.templateId
        let originalCreatedAt = mode.createdAtMs

        mode.name = "Renamed Focus"
        mode.updatedAtMs = 2

        XCTAssertEqual(mode.id, originalId)
        XCTAssertEqual(mode.kind, originalKind)
        XCTAssertEqual(mode.templateId, originalTemplateId)
        XCTAssertEqual(mode.createdAtMs, originalCreatedAt)
        XCTAssertEqual(mode.name, "Renamed Focus")
    }

    // MARK: - Name validation

    func testNameValidation() {
        XCTAssertEqual(FlintMode.nameValidationError(""), .nameEmpty)
        XCTAssertEqual(FlintMode.nameValidationError("   \n\t  "), .nameEmpty)
        XCTAssertEqual(FlintMode.nameValidationError("A\u{0000}B"), .nameControlChars)
        XCTAssertEqual(FlintMode.nameValidationError("A\u{007F}B"), .nameControlChars)

        let fortyScalars = String(repeating: "a", count: 40)
        XCTAssertNil(FlintMode.nameValidationError(fortyScalars))
        let fortyOneScalars = String(repeating: "a", count: 41)
        XCTAssertEqual(FlintMode.nameValidationError(fortyOneScalars), .nameTooLong)

        XCTAssertNil(FlintMode.nameValidationError("  Focus  "))
    }

    // MARK: - Duration boundaries

    func testDurationBoundaries() {
        XCTAssertEqual(FlintMode.durationValidationError(4), .durationRange)
        XCTAssertNil(FlintMode.durationValidationError(5))
        XCTAssertNil(FlintMode.durationValidationError(1440))
        XCTAssertEqual(FlintMode.durationValidationError(1445), .durationRange)
        XCTAssertEqual(FlintMode.durationValidationError(0), .durationRange)
        XCTAssertEqual(FlintMode.durationValidationError(-5), .durationRange)

        XCTAssertEqual(FlintMode.durationValidationError(6), .durationStep)
        XCTAssertEqual(FlintMode.durationValidationError(7), .durationStep)
        XCTAssertNil(FlintMode.durationValidationError(10))
    }

    // MARK: - App group reference / readiness

    func testMissingAppGroupIsValidButUnconfigured() {
        let mode = FlintMode(
            id: "mode.custom.12345678-1234-1234-1234-1234567890ab",
            name: "Custom",
            durationMinutes: 30,
            appGroupId: nil,
            breakLevel: .easy,
            kind: .custom
        )
        XCTAssertEqual(mode.readiness(), .setupRequired)
        XCTAssertTrue(mode.readiness().isValid)
        XCTAssertFalse(mode.readiness().isReadyToLaunch)
        XCTAssertTrue(mode.readiness().isSetupRequired)
    }

    func testPresentSyntacticallyValidAppGroupIdIsConfiguredAtModelLevel() {
        let mode = FlintMode(
            id: "mode.custom.12345678-1234-1234-1234-1234567890ab",
            name: "Custom",
            durationMinutes: 30,
            appGroupId: "group-abc123",
            breakLevel: .harder,
            kind: .custom
        )
        XCTAssertEqual(mode.readiness(), .validConfigured)
        XCTAssertNil(FlintMode.appGroupIdValidationError("group-abc123"))
        XCTAssertNil(FlintMode.appGroupIdValidationError("ABCDEF12"))
    }

    func testMalformedAppGroupIdIsInvalid() {
        XCTAssertEqual(FlintMode.appGroupIdValidationError(""), .appGroupIdInvalid)
        XCTAssertEqual(FlintMode.appGroupIdValidationError("   "), .appGroupIdInvalid)
        XCTAssertEqual(FlintMode.appGroupIdValidationError(" leading"), .appGroupIdInvalid)
        XCTAssertEqual(FlintMode.appGroupIdValidationError("trailing "), .appGroupIdInvalid)
        XCTAssertEqual(FlintMode.appGroupIdValidationError("bad\u{0000}id"), .appGroupIdInvalid)
        XCTAssertEqual(FlintMode.appGroupIdValidationError(String(repeating: "a", count: 129)), .appGroupIdInvalid)

        let mode = FlintMode(
            id: "mode.custom.12345678-1234-1234-1234-1234567890ab",
            name: "Custom",
            durationMinutes: 30,
            appGroupId: "bad id with spaces",
            breakLevel: .easy,
            kind: .custom
        )
        if case .invalid(let errors) = mode.readiness() {
            XCTAssertTrue(errors.contains(.appGroupIdInvalid))
        } else {
            XCTFail("Expected invalid readiness")
        }
    }

    // MARK: - Schema / kind / template combinations

    func testUnsupportedSchemaIsInvalid() {
        let mode = FlintMode(
            id: "mode.custom.12345678-1234-1234-1234-1234567890ab",
            name: "Custom",
            durationMinutes: 30,
            appGroupId: "group-1",
            breakLevel: .easy,
            kind: .custom,
            schemaVersion: 999
        )
        if case .invalid(let errors) = mode.readiness() {
            XCTAssertTrue(errors.contains(.schemaUnsupported))
        } else {
            XCTFail("Expected invalid readiness")
        }
    }

    func testBuiltInAndCustomIdentityInvariants() {
        let builtIn = FlintMode.makeBuiltIn(from: FlintMode.builtInTemplates[0], nowMs: 10)
        XCTAssertEqual(builtIn.id, "mode_study")
        XCTAssertEqual(builtIn.kind, .builtIn)
        XCTAssertEqual(builtIn.templateId, "study")
        XCTAssertEqual(builtIn.readiness(), .setupRequired) // no app group by default

        var configuredBuiltIn = builtIn
        configuredBuiltIn.appGroupId = "group-1"
        XCTAssertEqual(configuredBuiltIn.readiness(), .validConfigured)

        let custom = FlintMode(
            id: "mode.custom.12345678-1234-1234-1234-1234567890ab",
            name: "Deep Work",
            durationMinutes: 60,
            appGroupId: "group-1",
            breakLevel: .harder,
            kind: .custom,
            templateId: nil
        )
        XCTAssertEqual(custom.readiness(), .validConfigured)
    }

    func testUnsupportedKindTemplateCombinations() {
        let missingTemplate = FlintMode(
            id: "mode_study",
            name: "Study",
            durationMinutes: 120,
            appGroupId: "group-1",
            breakLevel: .easy,
            kind: .builtIn,
            templateId: nil
        )
        XCTAssertTrue(missingTemplate.validationErrors().contains(.templateMissing))

        let wrongTemplate = FlintMode(
            id: "mode_study",
            name: "Study",
            durationMinutes: 120,
            appGroupId: "group-1",
            breakLevel: .easy,
            kind: .builtIn,
            templateId: "work"
        )
        XCTAssertTrue(wrongTemplate.validationErrors().contains(.templateInvalid))

        let reservedCustom = FlintMode(
            id: "mode_study",
            name: "Fake",
            durationMinutes: 120,
            appGroupId: "group-1",
            breakLevel: .easy,
            kind: .custom,
            templateId: nil
        )
        let reservedErrors = reservedCustom.validationErrors()
        XCTAssertTrue(reservedErrors.contains(.reservedId) || reservedErrors.contains(.idInvalid))
    }

    func testCustomModeMayReferenceKnownBuiltInTemplateAsProvenance() {
        let custom = FlintMode(
            id: "mode.custom.12345678-1234-1234-1234-1234567890ab",
            name: "Custom Study",
            durationMinutes: 60,
            appGroupId: "group-1",
            breakLevel: .easy,
            kind: .custom,
            templateId: "study"
        )
        XCTAssertEqual(custom.readiness(), .validConfigured)
        XCTAssertTrue(custom.validationErrors().isEmpty)
        XCTAssertEqual(custom.kind, .custom)
        XCTAssertEqual(custom.templateId, "study")
        XCTAssertFalse(FlintMode.BuiltInID.all.contains(custom.id))
    }

    func testMalformedCustomIdIsInvalid() {
        let bad = FlintMode(
            id: "custom-1",
            name: "Custom",
            durationMinutes: 60,
            appGroupId: "group-1",
            breakLevel: .easy,
            kind: .custom
        )
        XCTAssertTrue(bad.validationErrors().contains(.idInvalid))

        let badPrefix = FlintMode(
            id: "mode.custom.not-a-uuid",
            name: "Custom",
            durationMinutes: 60,
            appGroupId: "group-1",
            breakLevel: .easy,
            kind: .custom
        )
        XCTAssertTrue(badPrefix.validationErrors().contains(.idInvalid))
    }

    func testBreakLevelHardcoreIsUnsupportedForMode() {
        let mode = FlintMode(
            id: "mode.custom.12345678-1234-1234-1234-1234567890ab",
            name: "Custom",
            durationMinutes: 60,
            appGroupId: "group-1",
            breakLevel: .hardcore,
            kind: .custom
        )
        if case .invalid(let errors) = mode.readiness() {
            XCTAssertTrue(errors.contains(.breakLevelUnsupported))
        } else {
            XCTFail("Expected invalid readiness")
        }
    }

    func testCodableRoundTripConfiguredAndUnconfigured() throws {
        let configured = FlintMode(
            id: "mode.custom.12345678-1234-1234-1234-1234567890ab",
            name: "Configured",
            durationMinutes: 45,
            appGroupId: "group-abc123",
            breakLevel: .harder,
            kind: .custom,
            templateId: "study",
            createdAtMs: 100,
            updatedAtMs: 200,
            schemaVersion: 1
        )
        let unconfigured = FlintMode.makeBuiltIn(from: FlintMode.builtInTemplates[0], nowMs: 10)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let configuredData = try encoder.encode(configured)
        let configuredDecoded = try decoder.decode(FlintMode.self, from: configuredData)
        XCTAssertEqual(configuredDecoded, configured)
        XCTAssertEqual(configuredDecoded.readiness(), .validConfigured)

        let unconfiguredData = try encoder.encode(unconfigured)
        let unconfiguredDecoded = try decoder.decode(FlintMode.self, from: unconfiguredData)
        XCTAssertEqual(unconfiguredDecoded, unconfigured)
        XCTAssertEqual(unconfiguredDecoded.readiness(), .setupRequired)
    }

    func testStrictCustomIdFormatRejectsUppercaseUuidSuffix() {
        let uppercase = "mode.custom.12345678-1234-1234-1234-1234567890AB"
        XCTAssertFalse(FlintMode.isValidCustomId(uppercase))
        let mode = FlintMode(
            id: uppercase,
            name: "Custom",
            durationMinutes: 60,
            appGroupId: "group-1",
            breakLevel: .easy,
            kind: .custom
        )
        XCTAssertTrue(mode.validationErrors().contains(.idInvalid))
    }

    func testStrictCustomIdFormatIsIntentionalDivergenceFromAndroid() {
        // Android allows non-blank non-reserved custom IDs; iOS intentionally requires mode.custom.<lowercase-uuid>.
        let androidLikeId = FlintMode(
            id: "mode_custom_reading",
            name: "Custom",
            durationMinutes: 60,
            appGroupId: "group-1",
            breakLevel: .easy,
            kind: .custom
        )
        XCTAssertTrue(androidLikeId.validationErrors().contains(.idInvalid))
    }

    func testUnsupportedSchemaValues() {
        for schema in [0, 2, -1] {
            let mode = FlintMode(
                id: "mode.custom.12345678-1234-1234-1234-1234567890ab",
                name: "Custom",
                durationMinutes: 60,
                appGroupId: "group-1",
                breakLevel: .easy,
                kind: .custom,
                schemaVersion: schema
            )
            XCTAssertTrue(mode.validationErrors().contains(.schemaUnsupported), "schema \(schema)")
        }
    }

    func testDurationBoundaryAndStepCombinations() {
        XCTAssertNil(FlintMode.durationValidationError(5))
        XCTAssertNil(FlintMode.durationValidationError(10))
        XCTAssertNil(FlintMode.durationValidationError(1440))
        XCTAssertEqual(FlintMode.durationValidationError(6), .durationStep)
        XCTAssertEqual(FlintMode.durationValidationError(1439), .durationStep)
    }

    func testWhitespaceOnlyAppGroupIdIsInvalidButNilIsSetupRequired() {
        let nilGroup = FlintMode(
            id: "mode.custom.12345678-1234-1234-1234-1234567890ab",
            name: "Custom",
            durationMinutes: 60,
            appGroupId: nil,
            breakLevel: .easy,
            kind: .custom
        )
        XCTAssertEqual(nilGroup.readiness(), .setupRequired)

        let whitespaceGroup = FlintMode(
            id: "mode.custom.12345678-1234-1234-1234-1234567890ab",
            name: "Custom",
            durationMinutes: 60,
            appGroupId: "   ",
            breakLevel: .easy,
            kind: .custom
        )
        if case .invalid(let errors) = whitespaceGroup.readiness() {
            XCTAssertTrue(errors.contains(.appGroupIdInvalid))
        } else {
            XCTFail("Expected invalid readiness for whitespace-only appGroupId")
        }
    }

    func testInvalidModeNeverReportsSetupRequired() {
        let invalidAndMissingGroup = FlintMode(
            id: "mode.custom.12345678-1234-1234-1234-1234567890ab",
            name: " ",
            durationMinutes: 60,
            appGroupId: nil,
            breakLevel: .easy,
            kind: .custom
        )
        if case .invalid(let errors) = invalidAndMissingGroup.readiness() {
            XCTAssertTrue(errors.contains(.nameEmpty))
        } else {
            XCTFail("Expected invalid readiness, not setupRequired")
        }
        XCTAssertFalse(invalidAndMissingGroup.readiness().isSetupRequired)
    }

    func testBuiltInIdTemplateMismatchMatrix() {
        for template in FlintMode.builtInTemplates {
            let correct = FlintMode.makeBuiltIn(from: template)
            XCTAssertTrue(correct.validationErrors().isEmpty, "expected valid built-in \(template.modeId)")

            let missingTemplate = FlintMode(
                id: template.modeId, name: template.name, durationMinutes: template.defaultDurationMinutes,
                appGroupId: "group-1", breakLevel: .easy, kind: .builtIn, templateId: nil
            )
            XCTAssertTrue(missingTemplate.validationErrors().contains(.templateMissing), "missing template \(template.modeId)")

            let wrongTemplateId = FlintMode.builtInTemplates.first(where: { $0.templateId != template.templateId })!.templateId
            let wrongTemplate = FlintMode(
                id: template.modeId, name: template.name, durationMinutes: template.defaultDurationMinutes,
                appGroupId: "group-1", breakLevel: .easy, kind: .builtIn, templateId: wrongTemplateId
            )
            XCTAssertTrue(wrongTemplate.validationErrors().contains(.templateInvalid), "wrong template \(template.modeId)")
        }
    }

    func testUnicodeAndControlCharacterEdgeCases() {
        XCTAssertEqual(FlintMode.nameValidationError("A\u{0000}B"), .nameControlChars)
        XCTAssertEqual(FlintMode.nameValidationError("A\u{007F}B"), .nameControlChars)
        XCTAssertEqual(FlintMode.nameValidationError("Line\nBreak"), .nameControlChars)

        // C1 control U+0080 is not treated as control by Android-aligned check (<0x20 or DEL).
        XCTAssertNil(FlintMode.nameValidationError("A\u{0080}B"))

        // Unicode scalar count: emoji is 1 scalar.
        let emojiName = String(repeating: "\u{1F600}", count: 40)
        XCTAssertNil(FlintMode.nameValidationError(emojiName))
        let tooLongEmoji = String(repeating: "\u{1F600}", count: 41)
        XCTAssertEqual(FlintMode.nameValidationError(tooLongEmoji), .nameTooLong)
    }
}
