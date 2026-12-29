import SwiftUI
import DeviceActivity
import FlintCore

enum StatsReportHelpPresentation {
    static let title = "Screen Time reports"
    static let dismissButtonTitle = "Done"
}

/// App-owned focus history and Screen Time are separate sections. Usage numbers stay in
/// DeviceActivityReport; only the extension can decide whether returned usage is empty.
struct StatsView: View {
    @ObservedObject var auth: AuthorizationModel
    @EnvironmentObject private var appLock: FlintAppLock
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var range: InsightsRange = .week
    @State private var referenceDate = Date()
    @State private var reportID = UUID()
    @State private var accessFeedback: String?
    @State private var showReportHelp = false
    @ObservedObject private var history = FocusHistoryModel.shared
    private let context = DeviceActivityReport.Context("Total Activity")

    private var availability: InsightsAvailability {
        .resolve(auth.status, isSimulator: InsightsAvailability.isSimulator)
    }

    private var filter: DeviceActivityFilter {
        DeviceActivityFilter(
            segment: .daily(during: range.dateInterval(containing: referenceDate)),
            users: .all,
            devices: .init([.iPhone, .iPad])
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let gutter: CGFloat = geometry.size.width <= 380 ? 16 : 20
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, gutter)
                    .padding(.top, 8)

                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        FocusHistorySection(
                            history: history,
                            range: range,
                            isAppLocked: appLock.state.isLocked || appLock.state.isProtected
                        )
                        screenTimeCard
                    }
                    .padding(.horizontal, gutter)
                    .padding(.top, 18)
                    .padding(.bottom, 32)
                }
            }
            .flintTabBarInset()
        }
        .onAppear { refresh(); history.refresh() }
        .onChange(of: scenePhase) { if $0 == .active { refresh(); history.refresh() } }
        .onChange(of: range) { _ in reloadReport() }
        .sheet(isPresented: $showReportHelp) { reportHelp }
    }

    private var screenTimeCard: some View {
        FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Screen Time").flintTitle(22).accessibilityAddTraits(.isHeader)
                    Spacer()
                }
                screenTimeContent
            }
        }
    }

    @ViewBuilder
    private var screenTimeContent: some View {
        if availability == .report {
            VStack(spacing: 12) {
                DeviceActivityReport(context, filter: filter)
                    .id(reportID)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .frame(minHeight: 500)
                Button { showReportHelp = true } label: {
                    Text("Report help")
                        .font(FlintFont.text(14, weight: .semibold))
                        .foregroundStyle(FlintBrand.emberText)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
        } else {
            unavailableContent
        }
    }

    private var header: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Insights").flintTitle(32).accessibilityAddTraits(.isHeader)
                    rangePicker
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .center, spacing: 12) {
                    Text("Insights").flintTitle(32).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 12)
                    rangePicker.fixedSize()
                }
            }
        }
    }

    private var rangePicker: some View {
        FlintSegmented(options: [(InsightsRange.today, "Today"), (.week, "7 days")],
                       selection: $range, height: 44, compact: true)
            .accessibilityIdentifier("insights.range")
    }

    private var unavailableContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(stateTitle)
                .font(FlintFont.text(18, weight: .bold, relativeTo: .headline))
                .foregroundStyle(FlintBrand.bone)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(stateDescription).flintSecondary(14)
                .fixedSize(horizontal: false, vertical: true)

            if availability == .needsAuthorization || availability == .needsSettings {
                if InsightsAvailability.isSimulator {
                    Text("Simulator can’t provide Screen Time reports. View Insights on a physical iPhone or iPad.")
                        .flintSecondary(13)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    AuthorizationControls(auth: auth, identifierPrefix: "insights.authorization", onApproved: refresh)
                }
            }

            if availability == .unavailable {
                Button("Check access again") {
                    refresh()
                    if availability == .unavailable {
                        let message = "Screen Time access could not be confirmed. Try again after checking Settings."
                        accessFeedback = message
                        UIAccessibility.post(notification: .announcement, argument: message)
                    }
                }
                .buttonStyle(GhostButtonStyle(height: 44))
                .disabled(auth.isRequesting)
                .accessibilityIdentifier("insights.checkAccess")
                if let accessFeedback {
                    Text(accessFeedback)
                        .flintSecondary(14)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("insights.accessFeedback")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var stateTitle: String {
        switch availability {
        case .needsAuthorization, .needsSettings: return "Screen Time access needed"
        case .simulator: return "Screen Time needs a device"
        case .unavailable: return "Screen Time is unavailable"
        case .report: return ""
        }
    }

    private var stateDescription: String {
        switch availability {
        case .needsAuthorization:
            return "Allow Screen Time to see your activity for \(range.description). Your usage stays on your device."
        case .needsSettings:
            return "Your activity for \(range.description) is unavailable while Screen Time access is off. Your usage stays on your device."
        case .simulator:
            return "Simulator can’t provide Screen Time reports for \(range.description). Run Flint on a physical iPhone or iPad and allow Screen Time to see your activity."
        case .unavailable:
            return "Flint couldn’t confirm Screen Time access. Check access again, or review Screen Time in Settings."
        case .report: return ""
        }
    }

    private func refresh() {
        auth.refresh()
        accessFeedback = nil
        reloadReport()
    }

    private func reloadReport() {
        referenceDate = Date()
        reportID = UUID()
    }

    private var reportHelp: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(StatsReportHelpPresentation.title).flintTitle(28).accessibilityAddTraits(.isHeader)
                    Text("If no report appears, try reloading or choosing another range. You can also check Flint’s Screen Time access in Settings and return here.")
                        .flintSecondary(15)
                    Text("Screen Time supplies the report. A blank report doesn’t mean you had no activity.")
                        .flintSecondary(15)
                    Button("Reload report") {
                        refresh()
                        showReportHelp = false
                    }
                    .buttonStyle(EmberButtonStyle())
                    Button(StatsReportHelpPresentation.dismissButtonTitle) { showReportHelp = false }
                        .buttonStyle(BoneButtonStyle())
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(24)
            }
            .background(FlintBrand.ground)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(StatsReportHelpPresentation.dismissButtonTitle) {
                        showReportHelp = false
                    }
                }
            }
        }
        .accessibilityAction(.escape) { showReportHelp = false }
    }
}

/// Adaptive top glow for Insights; stays light-friendly in light mode and warm-dark in dark mode.
struct InsightsBackdrop: View {
    var body: some View {
        RadialGradient(
            colors: [FlintBrand.ember.opacity(0.11), FlintBrand.ember.opacity(0)],
            center: .top,
            startRadius: 0,
            endRadius: 220
        )
        .frame(height: 220)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
