import Foundation
import Darwin
import UniformTypeIdentifiers

extension AssistantToolSettings.Folder {
    init(url: URL) throws {
        guard url.startAccessingSecurityScopedResource() else { throw ModelFailure("无法访问该文件夹") }
        defer { url.stopAccessingSecurityScopedResource() }
        guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw ModelFailure("请选择文件夹")
        }
        name = url.lastPathComponent
        bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func execute(_ request: AssistantRequest) async throws -> AssistantObservation {
        let task = Task.detached(priority: .userInitiated) { () throws -> AssistantObservation in
            var stale = false
            let root = try URL(resolvingBookmarkData: bookmark, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
            guard !stale, root.startAccessingSecurityScopedResource() else {
                throw ModelFailure("工作区授权已失效，请重新绑定文件夹")
            }
            defer { root.stopAccessingSecurityScopedResource() }
            try Task.checkCancellation()
            if request.action == .files {
                let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                                       options: [.skipsHiddenFiles, .skipsPackageDescendants])
                let names = urls.filter { url in
                    guard Self.supports(url.lastPathComponent),
                          let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
                    return values.isRegularFile == true && values.isSymbolicLink != true
                }.map(\.lastPathComponent).sorted()
                let text = names.prefix(60).joined(separator: "\n")
                return .init(summary: "找到 \(names.count) 个可读文件", evidence: String(text.prefix(5000)))
            }
            let path = request["path"]
            guard request.action == .readFile, Self.supports(path) else { throw ModelFailure("请选择工作区根目录内的文本文件") }
            let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard directory >= 0 else { throw ModelFailure("无法打开工作区") }
            defer { close(directory) }
            let file = openat(directory, path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard file >= 0 else { throw ModelFailure("文件不可用，请检查文件名") }
            let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
            var info = stat()
            guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 512 * 1024 else {
                throw ModelFailure("仅支持 512 KB 以内的普通文本文件")
            }
            let bytes = try handle.read(upToCount: 512 * 1024) ?? Data()
            guard let text = String(data: bytes, encoding: .utf8), !text.contains("\0") else {
                throw ModelFailure("文件需要使用 UTF-8 编码")
            }
            let excerpt = String(text.prefix(8000))
            return .init(summary: "已读取 \(excerpt.count) 字", evidence: excerpt + (excerpt.count < text.count ? "\n[内容已截断]" : ""))
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private static func supports(_ name: String) -> Bool {
        !name.hasPrefix(".") && !name.contains("/") && !name.contains("\\") &&
            !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
            ["txt", "md", "csv", "json", "log", "xml", "yaml", "yml"].contains((name as NSString).pathExtension.lowercased())
    }
}
