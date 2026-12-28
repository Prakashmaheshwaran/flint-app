import SwiftUI
import UIKit
import XCTest
import FlintCore
@testable import Flint

/// Offscreen unit and rendering checks for `RulePairingCard` using synthetic inputs only.
/// No storage reads, permissions, simulator assertions, or physical-device claims.
@MainActor
final class FlintRulePairingCardTests: XCTestCase {
    func testUnknownStorageShowsRetryAndNeverCreateEvenWhenCanCreateIsTrue() {
        for destination in RulePairingCard.Destination.allCases {
            for canCreate in [false, true] {
                for hasCategories in [false, true] {
                    let card = RulePairingCard(
                        destination: destination,
                        matches: nil,
                        hasCategories: hasCategories,
                        canCreate: canCreate,
                        create: {},
                        retry: {}
                    )
                    XCTAssertEqual(card.state, .unavailable)
                    XCTAssertTrue(card.showsRetryButton)
                    XCTAssertFalse(card.showsCreateButton)
                    XCTAssertNil(card.categoryNote)
                    XCTAssertTrue(card.resolvedMatches.isEmpty)
                    XCTAssertTrue(card.headingTitle.lowercased().contains("unavailable"))
                    XCTAssertTrue(card.retryAccessibilityLabel.contains(destination.pluralLabel))
                    XCTAssertFalse(card.bodyCopy.lowercased().contains("no overlap"))
                }
            }
        }
    }

    func testNameMatchesAvoidDuplicateCreationByDefaultAndPreserveDuplicateNamesInPriorityOrder() {
        let duplicatePriorityNames = ["Social", "Social", "Evening reading", "Late night"]
        for destination in RulePairingCard.Destination.allCases {
            let single = RulePairingCard(
                destination: destination,
                matches: ["Workday"],
                hasCategories: false,
                canCreate: true,
                create: {},
                retry: {}
            )
            XCTAssertEqual(single.state, .matched)
            XCTAssertFalse(single.showsCreateButton)
            XCTAssertFalse(single.showsRetryButton)
            XCTAssertEqual(single.visibleMatches, ["Workday"])
            XCTAssertEqual(single.overflowMatchCount, 0)
            XCTAssertTrue(single.headingTitle.lowercased().contains(destination.singularLabel))
            XCTAssertTrue(single.bodyCopy.lowercased().contains("not be active right now"))
            XCTAssertTrue(single.bodyCopy.lowercased().contains("own end times"))
            XCTAssertTrue(single.bodyCopy.lowercased().contains("whole day"))

            let multiple = RulePairingCard(
                destination: destination,
                matches: duplicatePriorityNames,
                hasCategories: true,
                canCreate: true,
                create: {},
                retry: {}
            )
            XCTAssertEqual(multiple.state, .matched)
            XCTAssertFalse(multiple.showsCreateButton)
            XCTAssertFalse(multiple.showsRetryButton)
            XCTAssertEqual(multiple.resolvedMatches, duplicatePriorityNames)
            XCTAssertEqual(multiple.visibleMatches, ["Social", "Social", "Evening reading"])
            XCTAssertEqual(multiple.overflowMatchCount, 1)
            XCTAssertTrue(multiple.headingTitle.lowercased().contains(destination.pluralLabel))
        }
    }

    func testCreationShownOnlyWhenMatchesEmptyAndCanCreateTrue() {
        for destination in RulePairingCard.Destination.allCases {
            let creatable = RulePairingCard(
                destination: destination,
                matches: [],
                hasCategories: false,
                canCreate: true,
                create: {},
                retry: {}
            )
            XCTAssertEqual(creatable.state, .availableToCreate)
            XCTAssertTrue(creatable.showsCreateButton)
            XCTAssertFalse(creatable.showsRetryButton)
            XCTAssertTrue(creatable.createButtonTitle.lowercased().contains(destination.singularLabel))
            XCTAssertTrue(creatable.createAccessibilityHint.lowercased().contains(destination.singularLabel))
            XCTAssertTrue(creatable.bodyCopy.lowercased().contains("own end times"))
            XCTAssertTrue(creatable.bodyCopy.lowercased().contains("whole day"))

            let hidden = RulePairingCard(
                destination: destination,
                matches: [],
                hasCategories: false,
                canCreate: false,
                create: {},
                retry: {}
            )
            XCTAssertEqual(hidden.state, .informationalOnly)
            XCTAssertFalse(hidden.showsCreateButton)
            XCTAssertFalse(hidden.showsRetryButton)
            XCTAssertTrue(hidden.bodyCopy.lowercased().contains("own end times"))
            XCTAssertTrue(hidden.bodyCopy.lowercased().contains("whole day"))
        }
    }

    func testCategoryWordingAvoidsGuessingMembership() {
        let sampleMatches: [[String]] = [[], ["Social"]]
        for destination in RulePairingCard.Destination.allCases {
            for matches in sampleMatches {
                let withCategories = RulePairingCard(
                    destination: destination,
                    matches: matches,
                    hasCategories: true,
                    canCreate: true,
                    create: {},
                    retry: {}
                )
                let note = withCategories.categoryNote
                XCTAssertNotNil(note)
                let lowered = (note ?? "").lowercased()
                XCTAssertTrue(lowered.contains("category"))
                XCTAssertTrue(lowered.contains("can’t see which apps"))
                XCTAssertFalse(lowered.contains("no overlap"))

                let withoutCategories = RulePairingCard(
                    destination: destination,
                    matches: matches,
                    hasCategories: false,
                    canCreate: true,
                    create: {},
                    retry: {}
                )
                XCTAssertNil(withoutCategories.categoryNote)
            }
        }
    }

    func testAllStatesFitSyntheticWidthsAndGrowAtAccessibilitySizes() {
        let cards: [RulePairingCard] = RulePairingCard.Destination.allCases.flatMap { destination in
            [
                RulePairingCard(
                    destination: destination,
                    matches: nil,
                    hasCategories: false,
                    canCreate: true,
                    create: {},
                    retry: {}
                ),
                RulePairingCard(
                    destination: destination,
                    matches: ["Social", "Social", "Evening social and video feeds", "Late night"],
                    hasCategories: true,
                    canCreate: true,
                    create: {},
                    retry: {}
                ),
                RulePairingCard(
                    destination: destination,
                    matches: [],
                    hasCategories: true,
                    canCreate: true,
                    create: {},
                    retry: {}
                ),
                RulePairingCard(
                    destination: destination,
                    matches: [],
                    hasCategories: false,
                    canCreate: false,
                    create: {},
                    retry: {}
                ),
            ]
        }

        for card in cards {
            for width: CGFloat in [240, 280, 303, 335, 362] {
                let regular = measure(card, width: width, size: .large)
                let xxxLarge = measure(card, width: width, size: .xxxLarge)
                let ax5 = measure(card, width: width, size: .accessibility5)
                XCTAssertGreaterThanOrEqual(regular.height, 44)
                XCTAssertGreaterThanOrEqual(xxxLarge.height, regular.height)
                XCTAssertGreaterThan(ax5.height, regular.height)
                XCTAssertLessThanOrEqual(regular.width, width + 0.5)
                XCTAssertLessThanOrEqual(xxxLarge.width, width + 0.5)
                XCTAssertLessThanOrEqual(ax5.width, width + 0.5)
            }

            // Keep compact in an existing editor at standard phone width and default type size.
            let editorWidth = measure(card, width: 335, size: .large)
            XCTAssertLessThan(editorWidth.height, 260)
        }
    }

    func testDisabledAndErrorStatesRenderCleanlyAtPhoneWidthsAndColorSchemes() throws {
        let errorCard = RulePairingCard(
            destination: .dailyLimit,
            matches: nil,
            hasCategories: false,
            canCreate: true,
            create: {},
            retry: {}
        )
        let disabledErrorCard = errorCard.disabled(true)
        let createCard = RulePairingCard(
            destination: .schedule,
            matches: [],
            hasCategories: true,
            canCreate: true,
            create: {},
            retry: {}
        )
        try capture(createCard, name: "Companion", width: 375, scheme: .light)
        let disabledCreateCard = createCard.disabled(true)
        let disabledMatchedCard = RulePairingCard(
            destination: .dailyLimit,
            matches: ["Social", "Social"],
            hasCategories: true,
            canCreate: false,
            create: {},
            retry: {}
        ).disabled(true)

        for width: CGFloat in [240, 303, 335] {
            for view in [
                AnyView(errorCard),
                AnyView(disabledErrorCard),
                AnyView(disabledCreateCard),
                AnyView(disabledMatchedCard),
            ] {
                let regular = measure(view, width: width, size: .large)
                let ax5 = measure(view, width: width, size: .accessibility5)
                XCTAssertGreaterThanOrEqual(regular.height, 44)
                XCTAssertGreaterThan(ax5.height, regular.height)
                XCTAssertLessThanOrEqual(regular.width, width + 0.5)
                XCTAssertLessThanOrEqual(ax5.width, width + 0.5)
            }
        }

        let stack = VStack(alignment: .leading, spacing: 14) {
            errorCard
            disabledErrorCard
            createCard
            disabledCreateCard
            disabledMatchedCard
        }

        for (width, scheme) in [(375.0, ColorScheme.light), (402.0, .dark)] {
            let standard = try capture(stack, name: "RulePairingCard", width: width, scheme: scheme)
            let large = try capture(stack, name: "RulePairingCard", width: width, scheme: scheme, size: .accessibility5)
            XCTAssertGreaterThan(large.height, standard.height)
        }
    }

    private func measure<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width, height: 2_000))
    }

    @discardableResult
    private func capture<V: View>(
        _ content: V,
        name: String,
        width: CGFloat,
        scheme: ColorScheme,
        size: DynamicTypeSize = .large
    ) throws -> CGSize {
        let view = content
            .padding(width <= 380 ? 16 : 20)
            .frame(width: width, alignment: .topLeading)
            .background(FlintBrand.ground)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.uiImage)
        XCTAssertEqual(image.size.width, width, accuracy: 0.5)
        let bytes = try XCTUnwrap(image.cgImage?.dataProvider?.data) as Data
        XCTAssertGreaterThan(Set(bytes.prefix(1_000_000)).count, 16)
        let attachment = XCTAttachment(image: image, quality: .original)
        attachment.name = "Flint-\(name)-\(Int(width))-\(scheme)-\(size)"
        attachment.lifetime = .keepAlways
        add(attachment)
        return image.size
    }
}
