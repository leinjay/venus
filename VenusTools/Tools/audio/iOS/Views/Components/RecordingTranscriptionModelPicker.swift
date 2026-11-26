import SwiftUI

struct RecordingTranscriptionModelPicker: View {
    @Binding var selection: RecordingTranscriptionModel
    @ObservedObject private var registry = ModelRegistry.shared
    @ObservedObject private var speechModels = OfflineSpeechModels.shared
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    private var selectableModels: [ModelConfiguration] {
        registry.configurations.filter { config in
            config.enabled && ModelPurpose.recordingTranscription.accepts(config)
        }
    }

    var body: some View {
        List {
            Section {
                ForEach(selectableModels) { config in transcriptionModelRow(config) }
            } header: {
                Text("语音转写模型")
            } footer: {
                Text("使用内置 Qwen3-ASR 1.7B 离线转写。")
            }
            if let error {
                Section {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppTheme.canvas)
        .navigationTitle("选择转写模型")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
        }
    }

    private func transcriptionModelRow(_ config: ModelConfiguration) -> some View {
        let isUnavailable = config.execution == .onDevice
            && ModelConfiguration.localSpeechIDs.contains(config.modelID)
            && !speechModels.isReady(config.modelID)
        let isSelected = registry.selected(.recordingTranscription)?.id == config.id
        var title = config.name
        title += config.execution == .onDevice ? " · 离线" : " · 在线"
        if isUnavailable { title += " · 未下载" }
        return Button {
            choose(.configuredService, configurationID: config.id)
        } label: {
            Label(title, systemImage: isSelected ? "checkmark.circle.fill" : "circle")
        }
        .disabled(isUnavailable)
    }

    private func choose(_ model: RecordingTranscriptionModel, configurationID: UUID?) {
        do {
            try registry.bind(configurationID, to: .recordingTranscription)
            selection = model
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
