import SwiftUI
import FamilyControls
import ManagedSettings
import FlintCore

/// E05 host summary around Apple's picker: what the selection holds, in words and — on a device
/// with Screen Time access — as app and site icons with categories included in the count. Tokens are opaque;
/// only Apple's `Label(token)` can show them, so nothing here reads or stores a name.
struct SelectionSummaryRow: View {
    let selection: FamilyActivitySelection
    /// Shown when nothing is picked yet, e.g. "Choose what rests".
    let emptyTitle: LocalizedStringKey
    /// Leads the counts once something is picked, e.g. "Block".
    var verb: LocalizedStringKey = "Block"
    /// Shown when categories are picked. Pass nil where categories aren't applied (allow lists
    /// ignore category picks).
    var categoryNote: LocalizedStringKey? = "A category includes every app in it."
    var maxIcons = 5
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.isEnabled) private var isEnabled

    static func accessibilityLabel(
        emptyTitle: String,
        verb: String,
        counts: SelectionCounts,
        categoryNote: String?
    ) -> String {
        if counts.total == 0 {
            return "\(emptyTitle), apps, categories and sites"
        }
        if counts.categories > 0, let note = categoryNote, !note.isEmpty {
            return "\(verb) \(counts.spokenSummary). \(note)"
        }
        return "\(verb) \(counts.spokenSummary)"
    }

    static func accessibilityHint(isEnabled: Bool) -> String {
        isEnabled ? "Opens Apple’s picker" : ""
    }

    private var accessibilityLabelText: Text {
        if counts.total == 0 {
            return Text("\(Text(emptyTitle)), apps, categories and sites")
        }
        if counts.categories > 0, let categoryNote {
            return Text("\(Text(verb)) \(counts.spokenSummary). \(Text(categoryNote))")
        }
        return Text("\(Text(verb)) \(counts.spokenSummary)")
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                if counts.total == 0 {
                    Text(emptyTitle)
                        .font(FlintFont.text(15, weight: .semibold))
                        .foregroundStyle(isEnabled ? FlintBrand.bone : FlintBrand.mist)
                    Text("Apps, categories and sites").flintSecondary()
                } else {
                    Text("\(Text(verb)) \(counts.summary)")
                        .font(FlintFont.text(15, weight: .semibold))
                        .foregroundStyle(isEnabled ? FlintBrand.bone : FlintBrand.mist)
                    if !typeSize.isAccessibilitySize { icons }
                    if counts.categories > 0, let categoryNote {
                        Text(categoryNote).flintSecondary()
                    }
                    if isEnabled {
                        Text("Tap to change").flintSecondary()
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if isEnabled {
                FlintChevron()
            }
        }
        // One concise label instead of every visible line and separator.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityHint(Self.accessibilityHint(isEnabled: isEnabled))
    }

    /// Keep one overflow count, even when only categories were selected.
    private var icons: some View {
        let targets = selection.flintPickedTargets
        return ViewThatFits(in: .horizontal) {
            FlintAppIconStack(targets: targets, size: 36, border: FlintBrand.card,
                              limit: maxIcons, totalCount: counts.total)
            FlintAppIconStack(targets: targets, size: 32, border: FlintBrand.card,
                              limit: min(2, maxIcons), totalCount: counts.total)
            FlintAppIconStack(targets: targets, size: 28, limit: 0, totalCount: counts.total)
        }
    }

    private var counts: SelectionCounts {
        SelectionCounts(apps: selection.applicationTokens.count,
                        categories: selection.categoryTokens.count,
                        sites: selection.webDomainTokens.count)
    }
}

/// Pure count wording, testable without tokens.
struct SelectionCounts: Equatable {
    var apps = 0
    var categories = 0
    var sites = 0

    var total: Int { apps + categories + sites }

    /// "3 apps · 1 category · 2 sites"; empty parts are omitted.
    var summary: String { parts.joined(separator: " · ") }

    /// "3 apps, 1 category, 2 sites" for VoiceOver, without the visual separator.
    var spokenSummary: String { parts.joined(separator: ", ") }

    /// Plural-aware through Foundation's automatic grammar agreement; no String Catalog needed.
    private var parts: [String] {
        var parts: [String] = []
        if apps > 0 { parts.append(Self.inflected(AttributedString(localized: "^[\(apps) app](inflect: true)"))) }
        if categories > 0 {
            parts.append(Self.inflected(AttributedString(localized: "^[\(categories) category](inflect: true)")))
        }
        if sites > 0 { parts.append(Self.inflected(AttributedString(localized: "^[\(sites) site](inflect: true)"))) }
        return parts
    }

    private static func inflected(_ text: AttributedString) -> String { String(text.characters) }
}

extension FamilyActivitySelection {
    /// The shield's allow-list exceptions are application tokens only.
    func scheduleSelection(allowList: Bool) -> FamilyActivitySelection {
        guard allowList else { return self }
        var apps = FamilyActivitySelection()
        apps.applicationTokens = applicationTokens
        return apps
    }

    /// Every picked app and site as a renderable tile. Categories are omitted: they carry no
    /// app icon and their members are opaque to Flint.
    var flintPickedTargets: [PickedTarget] {
        applicationTokens.map(PickedTarget.app) + webDomainTokens.map(PickedTarget.site)
    }
}
