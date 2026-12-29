import SwiftUI
import FlintCore

/// A wheel edits a wall-clock hour, independent of the date being scheduled. Use a fixed
/// reference so neither a flight nor a daylight-saving gap on the editing day changes it.
enum ScheduleDraftTime {
    static let calendar: Calendar = {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = .gmt
        return result
    }()

    static func value(hour: Int, minute: Int) -> Date {
        let hour = (0..<24).contains(hour) ? hour : 0
        let minute = (0..<60).contains(minute) ? minute : 0
        return Date(timeIntervalSinceReferenceDate: Double(hour * 60 + minute) * 60)
    }

    static func value(of date: Date, in calendar: Calendar) -> Date {
        value(hour: calendar.component(.hour, from: date), minute: calendar.component(.minute, from: date))
    }

    static func minutes(_ time: Date) -> Int {
        calendar.component(.hour, from: time) * 60 + calendar.component(.minute, from: time)
    }

    static func label(_ time: Date) -> String {
        let count = minutes(time)
        return FlintTodaySchedule.clock(count / 60, count % 60)
    }
}

/// The store accepts both an empty set and all seven days for daily schedules.
/// The editor must distinguish a cleared draft from a deliberate daily choice.
enum ScheduleDraftDays {
    static let everyDay = Set(FlintSchedule.weekdayRange)
    static let weekdays = Set(2...6)
    static let weekends: Set<Int> = [7, 1]

    static func editing(_ saved: Set<Int>) -> Set<Int> {
        saved.isEmpty ? everyDay : saved.intersection(everyDay)
    }

    static func stored(_ days: Set<Int>, original: Set<Int>?) -> Set<Int>? {
        guard !days.isEmpty, days.isSubset(of: everyDay) else { return nil }
        if days == everyDay && original != everyDay { return [] }
        return days
    }

    static func summary(_ days: Set<Int>) -> String {
        switch days {
        case everyDay: return "Every day"
        case weekdays: return "Weekdays"
        case weekends: return "Weekends"
        default: return days.count == 1 ? "1 day" : "\(days.count) days"
        }
    }
}

struct ScheduleWeekdays: View {
    @Binding var days: Set<Int>
    @Environment(\.dynamicTypeSize) private var typeSize

    private let week = [2, 3, 4, 5, 6, 7, 1]
    private let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private let presets = [ScheduleDraftDays.everyDay, ScheduleDraftDays.weekdays, ScheduleDraftDays.weekends]

    static func headerAccessibilityLabel(days: Set<Int>) -> String {
        days.isEmpty ? "Repeat on" : "Repeats, \(ScheduleDraftDays.summary(days))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(days.isEmpty ? "Repeat on" : "Repeats · \(ScheduleDraftDays.summary(days))")
                .font(FlintFont.text(15, weight: .semibold, relativeTo: .headline))
                .foregroundStyle(FlintBrand.bone)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Self.headerAccessibilityLabel(days: days))
                .accessibilityAddTraits(.isHeader)
            if typeSize.isAccessibilitySize {
                VStack(spacing: 6) {
                    ForEach(week, id: \.self) { day in dayButton(day, full: true) }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    row(week)
                    VStack(spacing: 6) {
                        row(Array(week.prefix(4)))
                        row(Array(week.suffix(3)))
                    }
                }
            }
            if days.isEmpty {
                Text("Choose at least one day to save.")
                    .font(FlintFont.text(14))
                    .foregroundStyle(FlintBrand.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            FlintWrappingLayout(spacing: 8) {
                ForEach(presets, id: \.self) { preset in
                    let selected = days == preset
                    Button { days = preset } label: {
                        Text(ScheduleDraftDays.summary(preset))
                            .font(FlintFont.text(13, weight: .semibold))
                            .foregroundStyle(selected ? FlintBrand.emberText : FlintBrand.mist)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, typeSize.isAccessibilitySize ? 20 : 12)
                            .padding(.vertical, 6)
                            .frame(minHeight: 44)
                            .overlay(RoundedRectangle(cornerRadius: 22)
                                .strokeBorder(selected ? FlintBrand.emberText : FlintBrand.controlBorder,
                                              lineWidth: selected ? 2 : 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Select \(ScheduleDraftDays.summary(preset).lowercased())")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private func row(_ days: [Int]) -> some View {
        HStack(spacing: 4) {
            ForEach(days, id: \.self) { day in dayButton(day, full: false) }
        }
    }

    private func dayButton(_ day: Int, full: Bool) -> some View {
        let selected = days.contains(day)
        let name = names[day - 1]
        return Button {
            if selected { days.remove(day) } else { days.insert(day) }
        } label: {
            HStack(spacing: 8) {
                if full {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .accessibilityHidden(true)
                }
                Text(full ? name : String(name.prefix(2)))
                    .font(FlintFont.text(14, weight: .bold))
                    .fixedSize(horizontal: !full, vertical: true)
            }
            .foregroundStyle(selected ? FlintBrand.onEmber : FlintBrand.mist)
            .padding(.horizontal, full ? 10 : 0)
            .padding(.vertical, full ? 8 : 0)
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44, alignment: full ? .leading : .center)
            .background(RoundedRectangle(cornerRadius: 14).fill(selected ? FlintBrand.ember : FlintBrand.card))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? .clear : FlintBrand.controlBorder))
            .overlay(alignment: .bottom) {
                if selected && !full {
                    Capsule().fill(FlintBrand.onEmber).frame(width: 12, height: 2).padding(.bottom, 5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityValue(selected ? "Included" : "Excluded")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
