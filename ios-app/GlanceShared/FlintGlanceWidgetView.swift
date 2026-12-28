import SwiftUI
import WidgetKit
import FlintCore

struct FlintGlanceEntry: TimelineEntry {
    let date: Date
    let input: FlintGlanceInput
    var presentation: FlintGlancePresentation { .init(input, at: date) }
}

struct FlintGlanceWidgetView: View {
    let entry: FlintGlanceEntry
    var familyOverride: WidgetFamily? = nil
    @Environment(\.widgetFamily) private var systemFamily
    private var family: WidgetFamily { familyOverride ?? systemFamily }
    private var model: FlintGlancePresentation { entry.presentation }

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
                if let end = model.countdownEnd { countdown(end) }
            }
        case .accessoryCircular:
            VStack(spacing: 2) {
                Image(systemName: "flame")
                if let end = model.countdownEnd { countdown(end).font(.caption2) }
                else { Text("Check").font(.caption2) }
            }
            .accessibilityLabel("Flint. \(model.title). Open Flint to check.")
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                if let end = model.countdownEnd {
                    HStack { countdown(end); Text("·"); nextOccurrence }.font(.caption)
                } else { nextOccurrence.font(.caption) }
                HStack(spacing: 3) {
                    Text("Focused today:").layoutPriority(1)
                    Text(model.historyValue).privacySensitive()
                }
                .font(.caption2)
                .lineLimit(1)
            }
        default:
            home
        }
    }

    private var home: some View {
        VStack(alignment: .leading, spacing: family == .systemSmall ? 2 : 6) {
            HStack(spacing: 3) {
                Label("FLINT", systemImage: "flame.fill")
                Spacer(minLength: 0)
                if let end = model.plannedEnd { Text("Ends"); Text(end, style: .time) }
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
                        nextOccurrence.font(.caption2).lineLimit(2)
                        Spacer(minLength: 0)
                        Text("Focused today").font(.caption2)
                        Text(model.historyValue).font(.headline).lineLimit(2).privacySensitive()
                        if let note = model.historyNote { Text(note).font(.caption2).lineLimit(2) }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            } else {
                protection
                nextOccurrence.font(.caption2).foregroundStyle(FlintBrand.mist).lineLimit(1)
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
        .accessibilityElement(children: .combine)
    }

    private var protection: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(model.title).font(family == .systemSmall ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                .lineLimit(2).minimumScaleFactor(0.8)
            if let phase = model.phaseSummary {
                Text(phase).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            if let cause = model.causeSummary {
                Text(cause).font(.caption2).lineLimit(1).minimumScaleFactor(0.7).privacySensitive()
            }
            if let end = model.countdownEnd {
                HStack { countdown(end).font(.headline); Text("to check").font(.caption2) }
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
