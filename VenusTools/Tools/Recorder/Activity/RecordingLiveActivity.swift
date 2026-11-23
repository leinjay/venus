import ActivityKit
import WidgetKit
import SwiftUI

@main
struct RecordingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            HStack {
                Image(systemName: "waveform.circle.fill").foregroundStyle(.red)
                Text("正在录音").font(.headline)
                Spacer()
                Text(context.state.startedAt, style: .timer).monospacedDigit()
            }.padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Label("正在录音", systemImage: "waveform") }
                DynamicIslandExpandedRegion(.trailing) { Text(context.state.startedAt, style: .timer).monospacedDigit() }
            } compactLeading: {
                Image(systemName: "waveform").foregroundStyle(.red)
            } compactTrailing: {
                Text(context.state.startedAt, style: .timer).monospacedDigit().frame(width: 45)
            } minimal: {
                Image(systemName: "waveform").foregroundStyle(.red)
            }
        }
    }
}
