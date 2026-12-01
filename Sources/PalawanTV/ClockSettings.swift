import SwiftUI

struct ClockSettings: View {
    @AppStorage(ClockPreference.showTime) private var showTime = false
    @AppStorage(ClockPreference.showDate) private var showDate = false
    @AppStorage(ClockPreference.use24Hours) private var use24Hours = false
    let close: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.82).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 24) {
                Text("Clock & Date")
                    .font(.system(size: 56, weight: .medium, design: .serif))
                    .padding(.bottom, 8)
                Toggle("Show Time", isOn: $showTime)
                    .accessibilityIdentifier("settings.time")
                Picker("Time format", selection: $use24Hours) {
                    Text("12-hour (AM/PM)").tag(false)
                    Text("24-hour").tag(true)
                }
                .pickerStyle(.segmented)
                Toggle("Show Date", isOn: $showDate)
                    .accessibilityIdentifier("settings.date")
                Button("Done", action: close)
                    .padding(.top, 12)
            }
            .frame(width: 660)
        }
        .preferredColorScheme(.dark)
        .onExitCommand(perform: close)
    }
}
