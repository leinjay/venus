import SwiftUI

struct AppStorageAnalysisView: View {
    @State private var snapshot: AppStorageSnapshot?
    @State private var refreshID = UUID()
    @State private var scanning = true

    var body: some View {
        List {
            if let snapshot {
                Section {
                    LabeledContent("总占用", value: size(snapshot.dataSize + snapshot.bundleSize))
                    LabeledContent("App 数据", value: size(snapshot.dataSize))
                    LabeledContent("安装包", value: size(snapshot.bundleSize))
                } header: {
                    Text("App 磁盘用量")
                } footer: {
                    Text("按本机文件占用统计，包含安装包和 App 数据目录。")
                }

                Section {
                    ForEach(snapshot.rows) { row in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.category.title)
                                Text("\(row.files) 个文件").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(size(row.bytes)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("数据明细")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("统计于 \(snapshot.measuredAt.formatted(date: .numeric, time: .shortened))")
                        if snapshot.skippedFiles { Text("有文件在统计中变化或无法读取，占用可能偏低。") }
                    }
                }
            } else {
                ProgressView("正在统计磁盘用量…")
            }
        }
        .navigationTitle("存储空间分析")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { refreshID = UUID() } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("刷新存储用量")
                    .disabled(scanning)
            }
        }
        .task(id: refreshID) { await scan() }
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func scan() async {
        scanning = true
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let bundle = Bundle.main.bundleURL
        let work = Task.detached(priority: .utility) { try AppStorageSnapshot.measure(home: home, bundle: bundle) }
        defer { scanning = false }
        do {
            let measured = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            if !Task.isCancelled { snapshot = measured }
        } catch { /* A canceled scan will restart when the page appears again. */ }
    }
}

private struct AppStorageSnapshot: Sendable {
    enum Category: CaseIterable, Sendable {
        case audio, recordingResults, recordingChunks, tasks, coreMLCache, metalCache, systemCache, uploadTemporary, temporary, settings, other

        var title: String {
            switch self {
            case .audio: "录音与待导入音频"
            case .recordingResults: "转写、分析与会议成果"
            case .recordingChunks: "录音分段缓存"
            case .tasks: "任务与对话"
            case .coreMLCache: "Core ML 编译缓存"
            case .metalCache: "Metal 图形缓存"
            case .systemCache: "其他框架缓存"
            case .uploadTemporary: "转写上传临时文件"
            case .temporary: "其他临时文件"
            case .settings: "设置与偏好"
            case .other: "其他 App 数据"
            }
        }

        init(path: String) {
            switch path {
            case let value where value.hasPrefix("Library/Application Support/VenusRecordings/Audio/") ||
                                 value.hasPrefix("Library/Application Support/VenusRecordings/Incoming/"):
                self = .audio
            case let value where value.hasPrefix("Library/Application Support/VenusRecordings/LiveASR/") ||
                                 value.hasPrefix("Library/Application Support/VenusRecordings/LiveASRv2/"):
                self = .recordingChunks
            case let value where value.hasPrefix("Library/Application Support/VenusRecordings/"):
                self = .recordingResults
            case let value where value.hasPrefix("Library/Application Support/Reminders/"):
                self = .tasks
            case let value where value.hasPrefix("Library/Caches/"):
                let folders = value.split(separator: "/")
                if folders.contains("com.apple.e5rt.e5bundlecache") { self = .coreMLCache }
                else if folders.contains("com.apple.metal") || folders.contains("com.apple.metalfe") { self = .metalCache }
                else { self = .systemCache }
            case let value where value.hasPrefix("tmp/"):
                let directory = value.split(separator: "/").dropFirst().first.map(String.init) ?? ""
                self = AppCacheMaintenance.isUploadDirectory(directory) ? .uploadTemporary : .temporary
            case let value where value.hasPrefix("Library/Preferences/") ||
                                 value.hasPrefix("Library/Application Support/Settings/"):
                self = .settings
            default:
                self = .other
            }
        }
    }

    struct Row: Identifiable, Sendable {
        let category: Category
        var bytes: Int64 = 0
        var files = 0
        var id: Category { category }
    }

    let rows: [Row]
    let bundleSize: Int64
    let measuredAt = Date()
    let skippedFiles: Bool

    var dataSize: Int64 { rows.reduce(0) { $0 + $1.bytes } }

    static func measure(home: URL, bundle: URL) throws -> Self {
        var rows: [Category: Row] = [:]
        var bundleSize: Int64 = 0
        var skipped = false
        try visitFiles(in: home, skipped: &skipped) { path, bytes in
            let category = Category(path: path)
            rows[category, default: Row(category: category)].bytes += bytes
            rows[category, default: Row(category: category)].files += 1
        }
        try visitFiles(in: bundle, skipped: &skipped) { _, bytes in bundleSize += bytes }
        return Self(rows: Category.allCases.map { rows[$0] ?? Row(category: $0) },
                    bundleSize: bundleSize, skippedFiles: skipped)
    }

    private static func visitFiles(in directory: URL, skipped: inout Bool,
                                   file: (String, Int64) -> Void) throws {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        var enumerationFailed = false
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys), errorHandler: { _, _ in
            enumerationFailed = true
            return true
        }) else {
            skipped = true
            return
        }

        let prefixLength = directory.standardizedFileURL.path.count + 1
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            guard let value = try? url.resourceValues(forKeys: keys) else { skipped = true; continue }
            if value.isSymbolicLink == true { enumerator.skipDescendants(); continue }
            guard value.isRegularFile == true else { continue }
            let relative = url.standardizedFileURL.path.dropFirst(prefixLength)
            file(String(relative), Int64(value.totalFileAllocatedSize ?? value.fileAllocatedSize ?? value.fileSize ?? 0))
        }
        skipped = skipped || enumerationFailed
    }
}
