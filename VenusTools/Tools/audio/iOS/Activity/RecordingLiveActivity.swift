import ActivityKit
import WidgetKit
import SwiftUI

@main
struct RecordingLiveActivity: Widget {
    // The blue background of the Venus app icon (sRGB #69C6F6).
    private let venusBlue = Color(red: 105 / 255, green: 198 / 255, blue: 246 / 255)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            HStack(spacing: 10) {
                Image(systemName: "waveform").font(.title2)
                VStack(alignment: .leading) {
                    Text(verbatim: "Venus").font(.headline)
                    Text("正在录音").font(.subheadline)
                }
                timer(context.state.startedAt)
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.trailing)
            }
            .padding()
            .foregroundStyle(.black)
            .activityBackgroundTint(venusBlue)
            .activitySystemActionForegroundColor(.black)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading) {
                        Label("Venus", systemImage: "waveform")
                            .font(.headline)
                            .foregroundStyle(venusBlue)
                        Text("正在录音").font(.caption)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    timer(context.state.startedAt)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(venusBlue)
                        .multilineTextAlignment(.trailing)
                }
            } compactLeading: {
                Image(systemName: "waveform").foregroundStyle(venusBlue)
            } compactTrailing: {
                timer(context.state.startedAt)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(minWidth: 0, idealWidth: 52, maxWidth: 52)
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(venusBlue)
            } minimal: {
                timer(context.state.startedAt)
                    .font(.system(size: 10, weight: .semibold))
                    .frame(minWidth: 0, idealWidth: 40, maxWidth: 40)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(venusBlue)
            }
            .keylineTint(venusBlue)
        }
    }

    private func timer(_ startedAt: Date) -> some View {
        Text(timerInterval: startedAt...Date.distantFuture, countsDown: false, showsHours: true)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.55)
    }
}
