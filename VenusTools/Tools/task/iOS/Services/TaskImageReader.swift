import UIKit
import Vision
import ImageIO

enum TaskImageReader {
    static func validatedJPEG(_ data: Data) throws -> Data {
        guard data.count <= 20 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 1,
              let type = CGImageSourceGetType(source) as String?, ["public.jpeg", "public.png", "public.heic"].contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 48_000_000 / height else { throw TaskFailure("仅支持 20 MB、4,800 万像素以内的单张 JPEG、PNG 或 HEIC 静态图片") }
        guard let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.9) else { throw TaskFailure("图片无法解码，请重新选择") }
        return jpeg
    }
    static func recognize(_ url: URL) async throws -> String {
        try await Task.detached {
            let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]; request.usesLanguageCorrection = true
            try VNImageRequestHandler(url: url).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            guard !text.isEmpty else { throw TaskFailure("没有识别到清晰文字。当前模式不理解无文字照片，请补充文字说明") }
            return text
        }.value
    }
}
