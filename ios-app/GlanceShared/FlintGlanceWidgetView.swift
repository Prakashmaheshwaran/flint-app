import SwiftUI
import WidgetKit
import FlintCore

struct FlintGlanceEntry: TimelineEntry {
    let date: Date
    let input: FlintGlanceInput
    var presentation: FlintGlancePresentation { .init(input, at: date) }
}

struct FlintGlanceWidgetView: View {
    static let redactedAccessibilityLabel = "Flint. Open Flint to check."

    let entry: FlintGlanceEntry
    var familyOverride: WidgetFamily? = nil
    @Environment(\.widgetFamily) private var systemFamily
    @Environment(\.redactionReasons) private var redactionReasons
    private var family: WidgetFamily { familyOverride ?? systemFamily }
    private var model: FlintGlancePresentation { entry.presentation }
    private var isPrivacyRedacted: Bool { redactionReasons.contains(.privacy) }

    enum HomeAccessibilityBehavior: Equatable {
        case combineChildren
        case ignoreChildren(label: String)
    }

    static func isTitlePrivacySensitive(_ status: FlintGlancePresentation.Status) -> Bool {
        status == .pass || status == .suspended
    }

    static func homeAccessibility(
        for model: FlintGlancePresentation,
        privacyRedacted: Bool
    ) -> HomeAccessibilityBehavior {
        if privacyRedacted {
            return .ignoreChildren(label: redactedAccessibilityLabel)
        }
        return .combineChildren
    }

    static func accessoryAccessibilityLabel(
        for model: FlintGlancePresentation,
        family: WidgetFamily,
        privacyRedacted: Bool
    ) -> String {
        if privacyRedacted {
            return redactedAccessibilityLabel
        }
        switch family {
        case .accessoryCircular:
            return "Flint. \(model.title). Open Flint to check."
        case .accessoryInline:
            var parts = ["Flint. \(model.title)."]
            if let end = model.countdownEnd {
                let time = end.formatted(date: .omitted, time: .shortened)
                parts.append(model.plannedEnd == end ? "Ends at \(time)." : "Check in by \(time).")
            }
            parts.append("Open Flint to check.")
            return parts.joined(separator: " ")
        case .accessoryRectangular:
            var parts = ["Flint. \(model.title)."]
            if let end = model.countdownEnd {
                let time = end.formatted(date: .omitted, time: .shortened)
                parts.append(model.plannedEnd == end ? "Ends at \(time)." : "Check in by \(time).")
            }
            if let start = model.nextStart {
                let formatted = start.formatted(.dateTime.weekday(.abbreviated).hour().minute())
                parts.append("Next \(formatted).")
            } else {
                parts.append("Next: open Flint to check.")
            }
            let spokenHistory = model.historyValue.replacingOccurrences(of: " · ", with: ", ")
            parts.append("Focused today: \(spokenHistory).")
            return parts.joined(separator: " ")
        default:
            return "Flint. \(model.title)."
        }
    }

    var body: some View {
        Group {
            if #available(iOS 17.0, *) {
                content.containerBackground(FlintBrand.ground, for: .widget)
            } else {
                content.padding(isAccessory ? 0 : 12)
                    .background(isAccessory ? Color.clear : FlintBrand.ground)
            }
        }
        .widgetURL(FlintGlancePresentation.openURL)
    }

    private var isAccessory: Bool {
        [.accessoryInline, .accessoryCircular, .accessoryRectangular].contains(family)
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryInline:
            HStack {
                Image(systemName: "flame")
                Text(model.title)
                    .privacySensitive(Self.isTitlePrivacySensitive(model.status))
                if let end = model.countdownEnd { countdown(end).privacySensitive() }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.accessoryAccessibilityLabel(
                for: model, family: .accessoryInline, privacyRedacted: isPrivacyRedacted
            ))
        case .accessoryCircular:
            VStack(spacing: 2) {
                Image(systemName: "flame")
                if let end = model.countdownEnd { countdown(end).font(.caption2).privacySensitive() }
                else { Text("Check").font(.caption2) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.accessoryAccessibilityLabel(
                for: model, family: .accessoryCircular, privacyRedacted: isPrivacyRedacted
            ))
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .privacySensitive(Self.isTitlePrivacySensitive(model.status))
                if let end = model.countdownEnd {
                    HStack(spacing: 4) {
                        countdown(end).privacySensitive()
                        Text("·").accessibilityHidden(true)
                        nextOccurrence.privacySensitive()
                    }
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                } else {
                    nextOccurrence
                        .font(.caption)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .privacySensitive()
                }
                HStack(spacing: 3) {
                    Text("Focused today:").layoutPriority(1)
                    Text(model.historyValue).privacySensitive()
                }
                .font(.caption2)
                .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.accessoryAccessibilityLabel(
                for: model, family: .accessoryRectangular, privacyRedacted: isPrivacyRedacted
            ))
        default:
            home
        }
    }

    private var home: some View {
        VStack(alignment: .leading, spacing: family == .systemSmall ? 2 : 6) {
            HStack(spacing: 3) {
                Label("FLINT", systemImage: "flame.fill")
                Spacer(minLength: 0)
                if let end = model.plannedEnd {
                    HStack(spacing: 3) {
                        Text("Ends")
                        Text(end, style: .time)
                    }
                    .privacySensitive()
                }
            }
            .font(.caption2.weight(.semibold)).foregroundStyle(FlintBrand.emberText).lineLimit(1)
            if family == .systemMedium {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        protection
                        Spacer(minLength: 0)
                        checked
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    VStack(alignment: .leading, spacing: 5) {
                        if let name = model.nextName {
                            Text(name).font(.caption.weight(.semibold)).lineLimit(1).privacySensitive()
                        }
                        nextOccurrence.font(.caption2).lineLimit(2).privacySensitive()
                        Spacer(minLength: 0)
                        Text("Focused today").font(.caption2)
                        Text(model.historyValue).font(.headline).lineLimit(2).privacySensitive()
                        if let note = model.historyNote { Text(note).font(.caption2).lineLimit(2) }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            } else {
                protection
                nextOccurrence.font(.caption2).foregroundStyle(FlintBrand.mist).lineLimit(1).privacySensitive()
                Spacer(minLength: 0)
                HStack(alignment: .firstTextBaseline) {
                    Text("Focused today").font(.caption2)
                    Spacer(minLength: 2)
                    Text(model.historyValue).font(.caption2.weight(.semibold)).lineLimit(2).privacySensitive()
                }
                checked
            }
        }
        .foregroundStyle(FlintBrand.bone)
        .modifier(HomeAccessibilityModifier(
            behavior: Self.homeAccessibility(for: model, privacyRedacted: isPrivacyRedacted)
        ))
    }

    private struct HomeAccessibilityModifier: ViewModifier {
        let behavior: HomeAccessibilityBehavior

        func body(content: Content) -> some View {
            switch behavior {
            case .combineChildren:
                content.accessibilityElement(children: .combine)
            case .ignoreChildren(let label):
                content
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(label)
            }
        }
    }

    private var protection: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(model.title).font(family == .systemSmall ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                .lineLimit(2).minimumScaleFactor(0.8)
                .privacySensitive(Self.isTitlePrivacySensitive(model.status))
            if let phase = model.phaseSummary {
                Text(phase).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7).privacySensitive()
            }
            if let cause = model.causeSummary {
                Text(cause).font(.caption2).lineLimit(1).minimumScaleFactor(0.7).privacySensitive()
            }
            if let end = model.countdownEnd {
                HStack { countdown(end).font(.headline).privacySensitive(); Text("to check").font(.caption2) }
            }
        }
    }

    private var checked: some View {
        HStack(spacing: 3) {
            if let checked = model.checkedAt { Text("Checked"); Text(checked, style: .time) }
            else { Text("Open Flint") }
        }
        .font(.caption2).foregroundStyle(FlintBrand.emberText).lineLimit(1)
    }

    @ViewBuilder private var nextOccurrence: some View {
        if let start = model.nextStart {
            HStack(spacing: 3) { Text("Next"); Text(start, format: .dateTime.weekday(.abbreviated).hour().minute()) }
        } else { Text("Next: open Flint to check") }
    }

    private func countdown(_ end: Date) -> some View {
        // timerInterval stops at zero; Date-style .timer would count up after the end.
        Text(timerInterval: entry.date...max(entry.date, end), countsDown: true)
            .monospacedDigit()
    }
}
