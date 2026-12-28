import SwiftUI
import AVKit

@MainActor @Observable
final class ReaderAudio {
    var playing = false
    var paused = false
    var index = 0
    var fraction = 0.0
    private var task: Task<Void, Never>?
    private var player: AVAudioPlayer?

    func stop() {
        task?.cancel()
        task = nil
        player?.stop()
        player = nil
        playing = false
        paused = false
    }

    func toggle() {
        paused.toggle()
        if paused { player?.pause() } else { player?.play() }
    }

    func start(client: ReaderClient, count: Int, from start: Int = 0, fraction offset: Double = 0,
               rate: Float = 1, progress: @escaping (Int, Double) -> Void = { _, _ in },
               finished: @escaping () -> Void = {}, load: @escaping (Int) async throws -> Data) {
        stop()
        guard start >= 0, start < count else { return }
        playing = true
        index = start
        task = Task {
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .spokenAudio)
                try session.setActive(true)
                for i in start..<count {
                    try Task.checkCancellation()
                    let data = try await load(i)
                    try Task.checkCancellation()
                    let audio = try AVAudioPlayer(data: data)
                    player = audio
                    audio.enableRate = true
                    audio.rate = rate
                    if i == start && offset < 1 { audio.currentTime = audio.duration * offset }
                    index = i
                    fraction = audio.currentTime / max(audio.duration, 0.001)
                    while paused { try await Task.sleep(for: .milliseconds(120)) }
                    guard audio.play() else { throw ReaderFailure.response(503, "无法播放音频") }
                    progress(i, fraction)
                    while audio.isPlaying || paused {
                        try await Task.sleep(for: .milliseconds(120))
                        fraction = audio.currentTime / max(0.001, audio.duration)
                    }
                    try Task.checkCancellation()
                    progress(i, 1)
                }
                playing = false
                player = nil
                finished()
            } catch {
                if !Task.isCancelled { playing = false; player = nil; client.report(error) }
            }
        }
    }
}

struct VoicePicker: View {
    @Environment(ReaderClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let voices: [ReaderVoice]
    let lang: String
    @Binding var selection: String
    @State private var search = ""
    @State private var group = ""
    @State private var model = ""
    @State private var player = ReaderAudio()
    @State private var preview = ""

    var body: some View {
        NavigationStack {
            List {
                Picker("模型", selection: $model) {
                    Text("全部").tag("")
                    ForEach(Set(voices.map(\.model)).sorted(), id: \.self) { Text($0).tag($0) }
                }
                Picker("分类", selection: $group) {
                    Text("全部").tag("")
                    ForEach(Set(voices.map(\.group)).sorted(), id: \.self) { Text($0).tag($0) }
                }
                Section {
                    ForEach(voices.filter(matches)) { voice in
                        HStack {
                            Button {
                                selection = voice.id
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(voice.name)
                                        Text(voice.model + " · " + voice.group).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if voice.id == selection { Image(systemName: "checkmark") }
                                }
                            }.buttonStyle(.borderless)
                            Button(player.playing && preview == voice.id ? "停止" : "试听") {
                                if player.playing && preview == voice.id { player.stop(); return }
                                preview = voice.id
                                let text = lang == "ja" ? "風が吹いて、ページがめくれました。" :
                                    lang == "en" || voice.group == "英文" ? "A gentle breeze turned the pages of the book." : "晚风吹过树梢，翻开了下一页。"
                                player.start(client: client, count: 1) { _ in
                                    try await client.speech(text: text, voice: voice.id, lang: lang)
                                }
                            }.buttonStyle(.bordered)
                        }
                    }
                } header: {
                    Text("阿里云试听和朗读会将文字发送至百炼并消耗额度。")
                }
            }.navigationTitle("选择声音").navigationBarTitleDisplayMode(.inline)
                .searchable(text: $search, prompt: "搜索声音、模型")
                .toolbar { Button("完成") { dismiss() } }
        }.onDisappear { player.stop() }
    }
    private func matches(_ v: ReaderVoice) -> Bool {
        (group.isEmpty || v.group == group) && (model.isEmpty || v.model == model) &&
            (search.isEmpty || (v.name + v.group + v.model).localizedCaseInsensitiveContains(search))
    }
}

struct NarrationBar: View {
    @Environment(\.readerActive) private var active
    @Environment(ReaderClient.self) private var client
    let text: String
    let lang: String
    @State private var player = ReaderAudio()
    @State private var voices: [ReaderVoice] = []
    @State private var voice = "melo"
    @State private var picker = false
    @State private var rate = 1.0
    var body: some View {
        HStack {
            if player.playing {
                Button(player.paused ? "继续" : "暂停") { player.toggle() }
                Button("停止") { player.stop() }
            } else {
                Button("朗读全文", systemImage: "speaker.wave.2") {
                    let chunks = ReaderText.chunks(text, limit: lang == "en" ? 210 : 112)
                        .filter { $0.rangeOfCharacter(from: .alphanumerics) != nil }
                    player.start(client: client, count: chunks.count, rate: Float(rate)) { i in
                        try await client.speech(text: chunks[i], voice: voice, lang: lang)
                    }
                }.disabled(text.isEmpty)
            }
            Spacer()
            Button(voices.first { $0.id == voice }?.name ?? "选择声音") { picker = true }.lineLimit(1)
            Menu(String(format: "%g×", rate)) {
                ForEach([0.75, 0.9, 1.0, 1.15, 1.3, 1.5], id: \.self) { v in
                    Button(String(format: "%g×", v)) { rate = v; player.stop() }
                }
            }
        }.font(.subheadline.weight(.medium)).padding(.vertical, 8)
            .task(id: lang) {
                player.stop()
                let local = ReaderVoice(id: lang == "zh" ? "melo" : "article-" + lang,
                                        name: lang == "zh" ? "中文朗读" : lang == "ja" ? "Nemo" : "Kokoro Heart",
                                        group: lang == "zh" ? "中文" : lang == "ja" ? "日语" : "英文", model: "本地合成", langs: [lang])
                voice = local.id
                voices = [local]
                let response: ReaderVoices? = try? await client.json("books/voices", [:])
                guard !Task.isCancelled else { return }
                var choices = response?.voices.filter { $0.langs?.contains(lang) ?? (lang == "zh") } ?? []
                if !choices.contains(where: { $0.id == local.id }) { choices.insert(local, at: 0) }
                voices = choices
                if let saved = UserDefaults.standard.string(forKey: client.storageKey + ".voice." + lang),
                   voices.contains(where: { $0.id == saved }) { voice = saved }
            }
            .onChange(of: active) { _, visible in
                if !visible && player.playing && !player.paused { player.toggle() }
            }
            .sheet(isPresented: $picker) {
                VoicePicker(voices: voices, lang: lang, selection: Binding(get: { voice }, set: {
                    player.stop(); voice = $0
                    UserDefaults.standard.set($0, forKey: client.storageKey + ".voice." + lang)
                }))
            }
            .onDisappear { player.stop() }
    }
}

struct ReaderMedia: View {
    @Environment(\.readerActive) private var active
    @Environment(ReaderClient.self) private var client
    let route: String
    var video = true
    @State private var player: AVPlayer?
    @State private var file: URL?
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let player {
                VideoPlayer(player: player).frame(height: video ? 230 : 104).clipShape(.rect(cornerRadius: 12))
                if let file { ShareLink(item: file, label: { Label("下载或分享", systemImage: "square.and.arrow.up") }) }
            } else if loading {
                ProgressView("正在准备媒体")
            } else {
                Button(video ? "播放视频" : "播放音频", systemImage: "play.circle") { loading = true }
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .task(id: loading) {
            guard loading else { return }
            defer { loading = false }
            do {
                if let url = ReaderText.link(route) {
                    player = AVPlayer(url: url)
                } else {
                    let url = try await client.download(route)
                    file = url
                    player = AVPlayer(url: url)
                }
                if active { player?.play() }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }.onChange(of: active) { _, visible in if !visible { player?.pause() } }
        .onDisappear {
            player?.pause()
            player = nil
            if let file { try? FileManager.default.removeItem(at: file); self.file = nil }
        }
    }
}
