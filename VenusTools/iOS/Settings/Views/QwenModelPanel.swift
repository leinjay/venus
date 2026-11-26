import SwiftUI
import UniformTypeIdentifiers

struct QwenModelPanel: View {
    @ObservedObject private var model = LocalQwenService.shared
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var importer = false
    @State private var cellular = false
    @State private var delete = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Image(systemName: "sparkles"); Text("本机 Qwen3").font(.headline); Spacer(); if model.ready { Image(systemName: "checkmark.shield") } }
            Text(model.status).font(.caption).textSelection(.enabled)
            if model.preparing { ProgressView(value: model.progress); Button("暂停下载") { model.cancelDownload() } }
            else if !model.ready {
                Text("首次约 984 MB，需至少 2 GB 可用空间。准备后可离线使用，内容留在手机。").font(.caption).foregroundStyle(.secondary)
                HStack { Button("Wi-Fi 下载") { model.download() }; Button("导入目录") { importer = true } }.buttonStyle(.bordered)
                Button("使用蜂窝网络下载") { cellular = true }.font(.caption)
            } else { Button("删除模型", role: .destructive) { delete = true }.font(.caption).disabled(model.generating) }
        }.surfaceCard(padding: 14)
        .fileImporter(isPresented: $importer, allowedContentTypes: [.folder]) { result in if case .success(let url) = result { Task { await model.importDirectory(url) } } }
        .confirmationDialog("使用蜂窝网络下载约 984 MB 模型，可能产生流量费用", isPresented: $cellular, titleVisibility: .visible) { Button("继续下载") { model.download(allowsCellular: true) } }
        .confirmationDialog("删除本机 Qwen3 资源？", isPresented: $delete, titleVisibility: .visible) { Button("删除模型", role: .destructive) { Task { await model.remove() } } } message: {
            Text("以下配置将需要重新准备资源：" + registry.configurations.filter { $0.execution == .onDevice && $0.modelID == LocalQwenService.modelID }.map(\.name).joined(separator: "、") + "。配置、任务和已保存文字仍保留。")
        }
    }
}
