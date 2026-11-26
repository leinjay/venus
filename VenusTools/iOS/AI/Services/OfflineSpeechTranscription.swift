import Foundation
import MLX
import os
import SherpaOnnx
import SherpaOnnxC


enum OfflineSpeechTranscription {
    static func transcribe(_ url: URL, modelID: String, releaseMLXCache: Bool = false) async throws -> TimestampedSpeechTranscript {
        let modelName = modelID == ModelConfiguration.senseVoiceID ? "SenseVoice" : "Qwen3-ASR"
        return try await LocalModelDiagnostics.run("\(modelName) 转写") {
            try await transcribeInternal(url, modelID: modelID, modelName: modelName, releaseMLXCache: releaseMLXCache)
        }
    }

    private static func transcribeInternal(_ url: URL, modelID: String, modelName: String,
                                           releaseMLXCache: Bool) async throws -> TimestampedSpeechTranscript {
        let directory = try await OfflineSpeechModels.shared.beginUse(modelID)
        do {
            let worker = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                if releaseMLXCache { MLX.Memory.clearCache() }
                return try autoreleasepool { try recognize(url, modelID: modelID, modelName: modelName, directory: directory) }
            }
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            await OfflineSpeechModels.shared.endUse(modelID)
            return result
        } catch {
            await OfflineSpeechModels.shared.endUse(modelID)
            throw error
        }
    }

    private static func recognize(_ url: URL, modelID: String, modelName: String, directory: URL) throws -> TimestampedSpeechTranscript {
        let isSenseVoice = modelID == ModelConfiguration.senseVoiceID
        func memoryEvent(_ event: String) -> String {
            "\(event)（可用内存 \(os_proc_available_memory() / 1_048_576) MiB）"
        }
        LocalModelDiagnostics.record("\(modelName) 模型加载", memoryEvent("开始"))
        var config = sherpaOnnxOfflineRecognizerConfig(
            featConfig: sherpaOnnxFeatureConfig(),
            modelConfig: sherpaOnnxOfflineModelConfig(tokens: "", numThreads: 2)
        )
        let recognizer: OpaquePointer?
        if isSenseVoice {
            recognizer = directory.appendingPathComponent("model.int8.onnx").path.withCString { model in
                directory.appendingPathComponent("tokens.txt").path.withCString { tokens in
                    config.model_config.sense_voice.model = model
                    config.model_config.sense_voice.use_itn = 1
                    config.model_config.tokens = tokens
                    return SherpaOnnxCreateOfflineRecognizer(&config)
                }
            }
        } else {
            let optionsURL = FileManager.default.temporaryDirectory.appendingPathComponent("qwen3-asr-\(UUID().uuidString).conf")
            try Data("EnableCpuMemArena=0\nEnableMemPattern=0\nSessionConfig.session.disable_prepacking=1\n".utf8)
                .write(to: optionsURL, options: .atomic)
            defer { try? FileManager.default.removeItem(at: optionsURL) }
            recognizer = "cpu:\(optionsURL.path)".withCString { provider in
                config.model_config.provider = provider
                return directory.appendingPathComponent("conv_frontend.onnx").path.withCString { frontend in
                    directory.appendingPathComponent("encoder.int8.onnx").path.withCString { encoder in
                        directory.appendingPathComponent("decoder.int8.onnx").path.withCString { decoder in
                            directory.appendingPathComponent("tokenizer").path.withCString { tokenizer in
                                config.model_config.qwen3_asr.conv_frontend = frontend
                                config.model_config.qwen3_asr.encoder = encoder
                                config.model_config.qwen3_asr.decoder = decoder
                                config.model_config.qwen3_asr.tokenizer = tokenizer
                                config.model_config.qwen3_asr.max_total_len = 512
                                config.model_config.qwen3_asr.max_new_tokens = 512
                                config.model_config.qwen3_asr.temperature = 0.000001
                                config.model_config.qwen3_asr.top_p = 0.8
                                return SherpaOnnxCreateOfflineRecognizer(&config)
                            }
                        }
                    }
                }
            }
        }
        guard let recognizer else {
            let error = ModelFailure("\(modelName) 模型文件已就绪，但推理引擎初始化失败。")
            LocalModelDiagnostics.record("\(modelName) 模型加载", "失败", error: error)
            throw error
        }
        LocalModelDiagnostics.record("\(modelName) 模型加载", memoryEvent("完成"))
        defer {
            LocalModelDiagnostics.record("\(modelName) 模型释放", "开始")
            SherpaOnnxDestroyOfflineRecognizer(recognizer)
            LocalModelDiagnostics.record("\(modelName) 模型释放", "完成")
        }
        var samples: [Float] = []
        var segments: [TimestampedSpeechSegment] = []
        var offset: TimeInterval = 0
        let sampleRate = 16_000
        let chunkSize = sampleRate * (isSenseVoice ? 20 : 12)
        func decode(_ chunk: [Float]) throws {
            try Task.checkCancellation()
            if offset == 0 { LocalModelDiagnostics.record("\(modelName) 首段推理", memoryEvent("开始")) }
            guard let stream = SherpaOnnxCreateOfflineStream(recognizer) else { throw ModelFailure("无法创建语音识别任务。") }
            defer { SherpaOnnxDestroyOfflineStream(stream) }
            SherpaOnnxAcceptWaveformOffline(stream, Int32(sampleRate), chunk, Int32(chunk.count))
            SherpaOnnxDecodeOfflineStream(recognizer, stream)
            guard let result = SherpaOnnxGetOfflineStreamResult(stream) else { throw ModelFailure("语音模型未返回结果。") }
            defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }
            let text = result.pointee.text.map { String(cString: $0) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let duration = Double(chunk.count) / Double(sampleRate)
            if !text.isEmpty { segments.append(TimestampedSpeechSegment(start: offset, duration: duration, text: text)) }
            if offset == 0 { LocalModelDiagnostics.record("\(modelName) 首段推理", memoryEvent("完成")) }
            offset += duration
        }
        LocalModelDiagnostics.record("\(modelName) 读取音频并分段推理", "开始")
        try AudioSamples.read(from: url, sampleRate: sampleRate) { buffer in
            samples.append(contentsOf: buffer)
            while samples.count >= chunkSize {
                try decode(Array(samples.prefix(chunkSize)))
                samples.removeFirst(chunkSize)
            }
        }
        if !samples.isEmpty { try decode(samples) }
        LocalModelDiagnostics.record("\(modelName) 读取音频并分段推理", "完成")
        return TimestampedSpeechTranscript(text: segments.map(\.text).joined(), segments: segments)
    }
}
