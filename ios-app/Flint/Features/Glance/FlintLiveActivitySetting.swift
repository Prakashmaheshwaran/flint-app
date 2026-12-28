import ActivityKit
import SwiftUI
import FlintCore

struct FlintLiveActivitySetting: View {
    @AppStorage(FlintLiveActivityPreference.key) private var enabled = false

    static let bodyCopy = "Off by default. Show active focus timers, 5-minute breaks, and Emergency Pass recovery on your Lock Screen and Dynamic Island. Countdowns update locally while Flint can refresh and show \"Open Flint to check\" at zero or if out of date. App names, sites, and rule names are never shown. Open Flint to make changes."
    static let toggleAccessibilityHint = "Shows focus timers, 5-minute breaks, and Emergency Pass recovery on the Lock Screen and Dynamic Island. Updates locally and does not change protection."

    var body: some View {
        if #available(iOS 16.1, *) {
            FlintCard(radius: 20, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Live Activities", isOn: $enabled)
                        .toggleStyle(EmberToggleStyle())
                        .frame(minHeight: 44)
                        .accessibilityHint(Self.toggleAccessibilityHint)
                    Text(Self.bodyCopy)
                        .font(FlintFont.text(12)).foregroundStyle(FlintBrand.stone)
                        .fixedSize(horizontal: false, vertical: true)
                    if !ActivityAuthorizationInfo().areActivitiesEnabled {
                        Text("Live Activities are disabled in iOS Settings.")
                            .font(FlintFont.text(12)).foregroundStyle(FlintBrand.stone)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}
