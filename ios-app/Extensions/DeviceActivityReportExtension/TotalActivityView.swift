import CoreText
import SwiftUI
import UIKit
import FlintCore

/// Insights, as drawn inside the report extension: the total, a ridge of days with the peak
/// marked by the ember, and the apps reached for most. Mirrors design/ember-mist/E12-Insights.
struct TotalActivityView: View {
    let summary: ActivitySummary

    var body: some View {
        ScrollView {
            TotalActivityContent(summary: summary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.clear)
    }
}

/// The same report content is used by the on-device scroll container and pure SwiftUI render
/// tests. An unhosted test bundle cannot snapshot the platform-backed scrolling container.
struct TotalActivityContent: View {
    let summary: ActivitySummary
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isWeek: Bool { summary.days.count > 1 }
    private var peak: ActivitySummary.Day? { summary.days.max { $0.duration < $1.duration } }

    var body: some View {
        if summary.contentState == .activity {
            activityContent
        } else {
            emptyContent
        }
    }

    private var emptyContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(summary.contentState == .empty ? "No screen time recorded" : "No activity reported")
                .font(ReportFont.display(26, dynamicTypeSize: dynamicTypeSize))
                .foregroundStyle(FlintBrand.bone)
                .accessibilityAddTraits(.isHeader)
            Text(summary.contentState == .empty
                 ? "Screen Time recorded no usage in the selected range. Try another range, or return after using your apps."
                 : "Screen Time hasn’t supplied activity for the selected range. Try another range, or check back after using your device.")
                .font(ReportFont.text(16, dynamicTypeSize: dynamicTypeSize))
                .foregroundStyle(FlintBrand.mist)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
    }

    static func headerAccessibilityLabel(isWeek: Bool) -> String {
        isWeek ? "Screen Time, last 7 days" : "Screen Time today"
    }

    private var activityContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(isWeek ? "SCREEN TIME · LAST 7 DAYS" : "SCREEN TIME TODAY")
                    .font(ReportFont.text(11, medium: true, dynamicTypeSize: dynamicTypeSize))
                    .tracking(2)
                    .foregroundStyle(FlintBrand.mist)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(Self.headerAccessibilityLabel(isWeek: isWeek))
                    .accessibilityAddTraits(.isHeader)
                Text(Self.format(summary.total))
                    .font(ReportFont.display(52, dynamicTypeSize: dynamicTypeSize))
                    .tracking(-1)
                    .monospacedDigit()
                    .foregroundStyle(FlintBrand.bone)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .accessibilityLabel(Self.spokenFormat(summary.total))
                if isWeek, let peak, peak.duration > 0 {
                    Text("Your highest day was \(peak.start.formatted(.dateTime.weekday(.wide))), \(Self.format(peak.duration)).")
                        .font(ReportFont.text(14, dynamicTypeSize: dynamicTypeSize))
                        .foregroundStyle(FlintBrand.mist)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(Self.peakAccessibilityLabel(for: peak))
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 30)

            if isWeek {
                DayRidge(days: summary.days, peak: peak?.start)
                    .padding(.top, 12)
            }

            if !summary.apps.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("MOST REACHED FOR")
                        .font(ReportFont.text(11, medium: true, dynamicTypeSize: dynamicTypeSize))
                        .tracking(2)
                        .foregroundStyle(FlintBrand.mist)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 6)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(summary.apps) { app in
                        appRow(app)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, isWeek ? 8 : 30)
            }
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.clear)
    }

    private func appRow(_ app: ActivitySummary.App) -> some View {
        let pickupsText = "\(app.pickups) \(app.pickups == 1 ? "pickup" : "pickups")"
        let durationText = Self.format(app.duration)
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.name)
                        .font(ReportFont.text(15, medium: true, dynamicTypeSize: dynamicTypeSize))
                        .foregroundStyle(FlintBrand.bone)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(durationText)
                        .font(ReportFont.text(14, dynamicTypeSize: dynamicTypeSize))
                        .monospacedDigit()
                        .foregroundStyle(FlintBrand.mist)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(pickupsText)
                        .font(ReportFont.text(13, dynamicTypeSize: dynamicTypeSize))
                        .foregroundStyle(FlintBrand.mist)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 10)
            } else {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name)
                            .font(ReportFont.text(15, medium: true, dynamicTypeSize: dynamicTypeSize))
                            .foregroundStyle(FlintBrand.bone)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(pickupsText)
                            .font(ReportFont.text(13, dynamicTypeSize: dynamicTypeSize))
                            .foregroundStyle(FlintBrand.mist)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Text(durationText)
                        .font(ReportFont.text(14, dynamicTypeSize: dynamicTypeSize))
                        .monospacedDigit()
                        .foregroundStyle(FlintBrand.mist)
                        .fixedSize(horizontal: true, vertical: true)
                }
                .padding(.vertical, 8)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(FlintBrand.bone(0.08)).frame(height: 1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.appRowAccessibilityLabel(app))
    }

    static func format(_ t: TimeInterval) -> String {
        // Positive sub-minute usage stays distinct from a recorded zero.
        if t > 0, t < 60 { return "<1m" }
        let minutes = Int(t / 60)
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m)m" }
        return "\(h)h \(m)m"
    }

    static func spokenFormat(_ t: TimeInterval) -> String {
        guard t.isFinite, t > 0 else { return "0 minutes" }
        if t < 60 { return "under 1 minute" }
        let minutes = Int(t / 60)
        let h = minutes / 60, m = minutes % 60
        if h == 0 {
            return "\(m) \(m == 1 ? "minute" : "minutes")"
        }
        let hourPart = "\(h) \(h == 1 ? "hour" : "hours")"
        if m == 0 { return hourPart }
        return "\(hourPart) \(m) \(m == 1 ? "minute" : "minutes")"
    }

    static func appRowAccessibilityLabel(_ app: ActivitySummary.App) -> String {
        let pickups = "\(app.pickups) \(app.pickups == 1 ? "pickup" : "pickups")"
        return "\(app.name), \(spokenFormat(app.duration)), \(pickups)"
    }

    static func peakAccessibilityLabel(for peak: ActivitySummary.Day) -> String {
        "Your highest day was \(peak.start.formatted(.dateTime.weekday(.wide))), \(spokenFormat(peak.duration))."
    }

    static func ridgeAccessibilityLabel(for days: [ActivitySummary.Day]) -> String {
        days.map { "\($0.start.formatted(.dateTime.weekday(.wide))) \(spokenFormat($0.duration))" }
            .joined(separator: ", ")
    }
}

/// One point per day joined into a ridge line over a soft fill; the peak day carries the ember.
private struct DayRidge: View {
    let days: [ActivitySummary.Day]
    let peak: Date?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                let maxValue = max(days.map(\.duration).max() ?? 1, 1)
                let step = w / CGFloat(max(days.count, 1))
                let points = days.enumerated().map { i, day in
                    CGPoint(x: step * (CGFloat(i) + 0.5), y: 12 + (h - 24) * (1 - CGFloat(day.duration / maxValue)))
                }
                ZStack(alignment: .topLeading) {
                    if let first = points.first, let last = points.last {
                        Path { p in
                            p.move(to: CGPoint(x: 0, y: first.y))
                            points.forEach { p.addLine(to: $0) }
                            p.addLine(to: CGPoint(x: w, y: last.y))
                            p.addLine(to: CGPoint(x: w, y: h))
                            p.addLine(to: CGPoint(x: 0, y: h))
                            p.closeSubpath()
                        }
                        .fill(LinearGradient(colors: [FlintBrand.ridge, FlintBrand.ground], startPoint: .top, endPoint: .bottom))
                        Path { p in
                            p.move(to: CGPoint(x: 0, y: first.y))
                            points.forEach { p.addLine(to: $0) }
                            p.addLine(to: CGPoint(x: w, y: last.y))
                        }
                        .stroke(FlintBrand.bone(0.5), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
                    }
                    ForEach(Array(zip(days, points)), id: \.0.start) { day, point in
                        if day.start == peak {
                            Circle().fill(FlintBrand.ember.opacity(0.22)).frame(width: 24, height: 24).position(point)
                            Circle().fill(FlintBrand.ember).frame(width: 9, height: 9).position(point)
                        }
                    }
                }
            }
            .frame(height: 144)

            HStack(spacing: 0) {
                ForEach(days, id: \.start) { day in
                    let isToday = Calendar.current.isDateInToday(day.start)
                    Text(day.start.formatted(.dateTime.weekday(.narrow)))
                        .font(ReportFont.axisLabel(medium: isToday, dynamicTypeSize: dynamicTypeSize))
                        .foregroundStyle(isToday ? FlintBrand.bone : FlintBrand.stone)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TotalActivityContent.ridgeAccessibilityLabel(for: days))
    }
}

/// The report runs in its own process, so it registers its own copy of the bundled fonts.
enum ReportFont {
    private static let registered: Void = {
        for name in ["ShipporiMincho-Regular", "HankenGrotesk-Regular", "HankenGrotesk-Medium"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }()

    static func display(_ size: CGFloat, dynamicTypeSize: DynamicTypeSize? = nil) -> Font {
        _ = registered
        return UIFont(name: "ShipporiMincho-Regular", size: size) != nil
            ? .custom("ShipporiMincho-Regular", size: size, relativeTo: .title)
            : fallbackDisplay(size, dynamicTypeSize: dynamicTypeSize)
    }

    static func text(_ size: CGFloat, medium: Bool = false, dynamicTypeSize: DynamicTypeSize? = nil) -> Font {
        _ = registered
        let name = medium ? "HankenGrotesk-Medium" : "HankenGrotesk-Regular"
        return UIFont(name: name, size: size) != nil
            ? .custom(name, size: size, relativeTo: .body)
            : fallbackText(size, medium: medium, dynamicTypeSize: dynamicTypeSize)
    }

    /// Bounded Dynamic Type sizing for the 7-column weekday axis so narrow day letters grow at AX
    /// sizes without colliding horizontally or clipping at the bottom edge.
    static func axisLabel(medium: Bool, dynamicTypeSize: DynamicTypeSize? = nil) -> Font {
        _ = registered
        let scaled = min(scaledSize(11, textStyle: .caption2, dynamicTypeSize: dynamicTypeSize), 22)
        let name = medium ? "HankenGrotesk-Medium" : "HankenGrotesk-Regular"
        return UIFont(name: name, size: scaled) != nil
            ? .custom(name, fixedSize: scaled)
            : .system(size: scaled, weight: medium ? .medium : .regular)
    }

    /// Fallbacks keep the requested point size while scaling with Dynamic Type via `UIFontMetrics`:
    /// a missing bundled face must neither collapse 52 pt display type to a 28 pt text style nor
    /// ignore accessibility text sizes.
    static func fallbackDisplay(_ size: CGFloat, dynamicTypeSize: DynamicTypeSize? = nil) -> Font {
        .system(size: scaledSize(size, textStyle: .title1, dynamicTypeSize: dynamicTypeSize), design: .serif)
    }

    static func fallbackText(_ size: CGFloat, medium: Bool, dynamicTypeSize: DynamicTypeSize? = nil) -> Font {
        .system(
            size: scaledSize(size, textStyle: .body, dynamicTypeSize: dynamicTypeSize),
            weight: medium ? .medium : .regular
        )
    }

    static func scaledSize(
        _ size: CGFloat,
        textStyle: UIFont.TextStyle,
        dynamicTypeSize: DynamicTypeSize? = nil
    ) -> CGFloat {
        let traits = dynamicTypeSize.map {
            UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory($0))
        }
        return UIFontMetrics(forTextStyle: textStyle).scaledValue(for: size, compatibleWith: traits)
    }
}

#if DEBUG
#Preview {
    TotalActivityView(summary: ActivitySummary(total: 51_600, days: [], apps: [
        .init(name: "Instagram", duration: 15_000, pickups: 61),
    ]))
    .background(FlintBrand.ground)
}
#endif
