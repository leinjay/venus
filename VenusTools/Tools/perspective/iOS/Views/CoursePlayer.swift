import SwiftUI
import AVFoundation
import NaturalLanguage

@MainActor @Observable
final class CourseAudio {
    enum Page { case text, notes, practice }
    enum Order: String, CaseIterable { case sequence = "顺序播放", track = "单曲循环", sentence = "单句循环" }
    enum Mode: String, CaseIterable { case both = "英文与中文译文", original = "只看英文", blind = "盲听 · 隐藏原文" }
    var page = Page.text
    var mode = Mode.both
    var order = Order.sequence
    var speed: Float = 1 { didSet { audio?.rate = speed } }
    var size: CGFloat = 1
    var clip = ""
    var lines = [StudyLine]()
    var index = 0
    var currentLine: StudyLine? { lines.indices.contains(index) ? lines[index] : nil }
    var finished = 0
    var playing = false
    var loading = false
    var time = 0.0
    var duration = 0.0
    var message: String?
    var sleepUntil: Date?
    var translations = [Int: String]()
    private var date = ""
    private var audio: AVAudioPlayer?
    private var times: [[Int]?] = []
    private var windows = [ClosedRange<Double>?]()
    private let synth = AVSpeechSynthesizer()
    private var prepare: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var waiting = false
    private var cutoff: Double?
    private var translating = false

    static func clock(_ seconds: Double) -> String {
        let n = Int(max(0, seconds))
        return String(format: "%02d:%02d", n / 60, n % 60)
    }

    func configure(course: DailyLesson.Course, date: String, replay: LessonPlayback?, client: ReaderClient) {
        let same = self.date == date && clip == course.id
        if same && (audio != nil || loading) { return }
        prepare?.cancel()
        pause()
        audio = nil
        time = 0; duration = 0; message = nil; index = 0; cutoff = nil
        self.date = date; clip = course.id; page = .text
        translations.removeAll()
        let sentences = NLTokenizer(unit: .sentence)
        sentences.setLanguage(.english)
        var text = [String]()
        for paragraph in course.material.transcript ?? [] {
            sentences.string = paragraph
            sentences.enumerateTokens(in: paragraph.startIndex..<paragraph.endIndex) { range, _ in
                text.append(String(paragraph[range]).trimmingCharacters(in: .whitespacesAndNewlines))
                return true
            }
        }
        lines = StudyLine.lines(text)
        times = course.recording(replay)?.times ?? []
        windows = lines.map { $0.window(times) }
        if order == .sentence && !timed { order = .sequence }
        guard course.audioFile(replay) != nil || course.directAudio != nil else { loading = false; return }
        loading = true
        prepare = Task {
            do {
                let bytes: Data
                if let file = course.audioFile(replay) {
                    bytes = try await client.data("media/" + file)
                } else if let url = course.directAudio {
                    let config = URLSessionConfiguration.ephemeral
                    config.httpCookieStorage = nil
                    config.urlCredentialStorage = nil
                    let connection = URLSession(configuration: config, delegate: RemoteRedirectGuard(), delegateQueue: nil)
                    defer { connection.finishTasksAndInvalidate() }
                    let (data, response) = try await connection.data(from: url)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ReaderFailure.invalid }
                    bytes = data
                } else { throw ReaderFailure.invalid }
                try Task.checkCancellation()
                let value = try AVAudioPlayer(data: bytes)
                value.enableRate = true
                audio = value
                duration = value.duration
                loading = false
                if waiting { waiting = false; toggle() }
            } catch {
                guard !Task.isCancelled else { return }
                loading = false
                waiting = false
                message = "暂时无法播放原声，请刷新重试。"
            }
        }
    }

    var timed: Bool { windows.contains { $0 != nil } }

    func translate(_ line: StudyLine, client: ReaderClient, retry: Bool = false) async {
        guard translations[line.id] == nil || retry else { return }
        do {
            while translating { try await Task.sleep(for: .milliseconds(90)) }
            try Task.checkCancellation()
            guard translations[line.id] == nil || retry else { return }
            translating = true
            defer { translating = false }
            var result = [String]()
            struct Reply: Decodable { let translation: String }
            for part in ReaderText.chunks(line.text, limit: 950) {
                let item: Reply = try await client.json("translate", ["text": part])
                try Task.checkCancellation()
                result.append(item.translation)
            }
            translations[line.id] = result.joined(separator: " ")
        } catch { if !Task.isCancelled { translations[line.id] = "" } }
    }

    func pause() {
        synth.stopSpeaking(at: .immediate)
        monitor?.cancel()
        waiting = false
        playing = false
        audio?.pause()
    }

    func seek(_ seconds: Double) {
        cutoff = nil
        time = min(duration, max(0, seconds))
        audio?.currentTime = time
        index = windows.lastIndex(where: { ($0?.lowerBound ?? .infinity) <= time }) ?? 0
    }

    func toggle() {
        if playing || waiting { pause(); return }
        if loading { waiting = true; return }
        guard let audio else {
            if let currentLine { replay(currentLine) }
            else { message = "本课请使用原站播放器。" }
            return
        }
        if time >= duration - 0.05 { seek(0) }
        cutoff = nil
        start(audio, rate: speed)
    }

    func replay(_ line: StudyLine, word: Int? = nil, rate: Float? = nil, continuous: Bool = false) {
        pause()
        index = line.id
        if let audio, let window = line.window(times, word: word) {
            cutoff = continuous ? nil : window.upperBound
            audio.currentTime = window.lowerBound
            time = window.lowerBound
            start(audio, rate: rate ?? speed)
        } else {
            let phrase = AVSpeechUtterance(string: word.map { line.words[$0] } ?? line.text)
            phrase.voice = AVSpeechSynthesisVoice(language: "en-US")
            phrase.rate = AVSpeechUtteranceDefaultSpeechRate * (rate ?? speed)
            synth.speak(phrase)
        }
    }

    func move(_ offset: Int) {
        guard lines.indices.contains(index + offset) else { return }
        replay(lines[index + offset], continuous: playing)
    }

    private func start(_ audio: AVAudioPlayer, rate: Float) {
        synth.stopSpeaking(at: .immediate)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        audio.rate = rate
        playing = audio.play()
        guard playing else { message = "无法播放音频"; return }
        monitor?.cancel()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
                guard let self, self.playing else { return }
                if let until = self.sleepUntil, until <= .now { self.sleepUntil = nil; self.pause(); return }
                self.time = audio.currentTime
                if let end = self.cutoff, self.time >= end || !audio.isPlaying {
                    self.pause(); self.cutoff = nil; return
                }
                if self.order == .sentence, self.windows.indices.contains(self.index), let range = self.windows[self.index] {
                    if self.time >= range.upperBound || !audio.isPlaying { audio.currentTime = range.lowerBound; audio.play() }
                } else if !audio.isPlaying {
                    if self.order == .track { self.seek(0); audio.play() }
                    else { self.playing = false; self.time = self.duration; self.finished += 1; return }
                } else if let next = self.windows.lastIndex(where: { ($0?.lowerBound ?? .infinity) <= self.time }), self.index != next {
                    self.index = next
                }
            }
        }
    }
}

struct CoursePlayer: View {
    @Environment(ReaderClient.self) private var client
    @Bindable var player: CourseAudio
    let lesson: DailyLesson
    let course: DailyLesson.Course
    let context: ReaderContext
    @Binding var level: String
    let back: () -> Void
    let queue: () -> Void
    @State private var folded = false
    @State private var showingVideo = false
    @State private var focus: StudyLine?
    @State private var jump = false
    @State private var locate = 0

    private var marks: Set<Int> { client.study.markedLines?[context.page] ?? [] }
    private var marked: Bool { marks.contains(player.index) }

    var body: some View {
        VStack(spacing: 0) {
            head
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if let message = player.message {
                            Text(message).font(.footnote).foregroundStyle(.secondary)
                        }
                        if player.page == .text { textPage }
                        else { exercises }
                    }.padding(.horizontal, 16).padding(.vertical, 18).frame(maxWidth: 780).frame(maxWidth: .infinity)
                }
                .onChange(of: player.index) { _, index in
                    if player.page == .text { withAnimation(.easeOut(duration: 0.22)) { proxy.scrollTo(index, anchor: .center) } }
                }
                .onChange(of: locate) { _, _ in proxy.scrollTo(player.index, anchor: .center) }
            }
            footer
        }
        .background(ReaderTheme.canvas)
        .sheet(item: $focus) { line in
            SentenceFocus(player: player, line: line, context: context).environment(client)
        }
        .sheet(isPresented: $jump) {
            NavigationStack {
                List(player.lines) { line in
                    Button {
                        jump = false
                        player.page = .text
                        player.replay(line, continuous: true)
                        locate += 1
                    } label: {
                        HStack(alignment: .top) {
                            Text("\(line.id + 1)").monospacedDigit().font(.caption)
                            Text(line.text).lineLimit(3)
                            Spacer()
                            if marks.contains(line.id) { Image(systemName: "bookmark.fill") }
                        }.foregroundStyle(player.index == line.id ? ReaderTheme.pine : ReaderTheme.ink)
                    }
                }.navigationTitle("段落定位").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("关闭") { jump = false } }
            }.presentationDetents([.medium, .large])
        }
    }

    private var language: some View {
        Picker("原文显示", selection: $player.mode) {
            ForEach(CourseAudio.Mode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
        }
    }

    private var head: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                Button("返回课程列表", systemImage: "chevron.left", action: back)
                Spacer()
                Menu { language } label: { Label("切换中英文显示", systemImage: "translate") }
                Menu {
                    Button("关闭定时") { player.sleepUntil = nil }
                    ForEach([10, 20, 30, 60], id: \.self) { minutes in
                        Button("\(minutes) 分钟") { player.sleepUntil = .now.addingTimeInterval(Double(minutes * 60)) }
                    }
                } label: { Label("定时停止", systemImage: player.sleepUntil == nil ? "moon.zzz" : "moon.zzz.fill") }
                Button(marked ? "取消标记" : "标记当前句", systemImage: marked ? "checkmark.square.fill" : "plus.square") { toggleMark() }
                    .disabled(player.currentLine == nil)
                Button("AI 助手", systemImage: "sparkles") {
                    var request = context
                    request.quote = player.mode == .blind ? "" : player.currentLine?.text ?? ""
                    client.assistant = request
                }
            }.labelStyle(.iconOnly).font(.system(size: 20)).frame(height: 54).padding(.horizontal, 17)
            Divider()
            HStack(spacing: 24) {
                tab("原文", .text)
                tab("笔记", .notes)
                Spacer(minLength: 0)
                Button(action: queue) {
                    HStack(spacing: 4) {
                        badge
                        Text(course.title).lineLimit(1).font(.system(size: 14))
                        Image(systemName: "chevron.right").font(.caption)
                    }
                }
            }.padding(.horizontal, 16).frame(height: 44)
            Divider()
        }.background(ReaderTheme.canvas).foregroundStyle(ReaderTheme.pine)
    }

    private var badge: some View {
        Text(course.difficulty).font(.system(size: 11, weight: .bold)).fixedSize()
            .foregroundStyle(course.badgeColor).padding(4).background(course.badgeColor.opacity(0.1), in: .rect(cornerRadius: 5))
    }

    private func tab(_ name: String, _ value: CourseAudio.Page) -> some View {
        Button(name) { player.page = value }
            .font(.system(size: 16, weight: player.page == value ? .bold : .medium))
            .fixedSize().frame(height: 44)
            .overlay(alignment: .bottom) { if player.page == value { ReaderTheme.pine.frame(height: 2) } }
    }

    private func toggleMark() {
        var saved = marks
        if marked { saved.remove(player.index) } else { saved.insert(player.index) }
        var all = client.study.markedLines ?? [:]
        all[context.page] = saved
        client.study.markedLines = all
    }

    @ViewBuilder private var textPage: some View {
        let material = course.material
        if material.videoFile != nil || material.videoEmbedUrl != nil || material.audioEmbedUrl != nil {
            DisclosureGroup("查看配套视频", isExpanded: $showingVideo) {
                if showingVideo {
                    if let file = material.videoFile { ReaderMedia(route: "media/" + file) }
                    else if let link = ReaderText.link(material.videoEmbedUrl ?? material.audioEmbedUrl) { Link("打开原站播放器", destination: link) }
                }
            }.font(.footnote).onChange(of: showingVideo) { _, open in if open { player.pause() } }
        }
        if player.lines.isEmpty {
            Text("本课暂无站内原文。")
            if let url = ReaderText.link(material.transcriptUrl ?? material.sourceLink) { Link("查看来源", destination: url) }
        } else if player.mode == .blind {
            ContentUnavailableView("盲听", systemImage: "headphones", description: Text("已隐藏原文"))
            Button("显示原文") { player.mode = .both }
        } else {
            ForEach(player.lines) { line in
                sentence(line).id(line.id)
            }
        }
    }

    private func sentence(_ line: StudyLine) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            let selected = player.index == line.id
            Button {
                player.replay(line, continuous: player.playing)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if marks.contains(line.id) { Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(.orange) }
                    Text(line.text).font(.custom("Georgia", size: 19 * player.size)).lineSpacing(7)
                        .foregroundStyle(selected ? ReaderTheme.pine : ReaderTheme.ink)
                        .background(selected ? ReaderTheme.sage : .clear)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(ScrollTapButtonStyle())
            .contextMenu {
                Button("逐词精听") { inspect(line) }
                Button("查词翻译") { client.lookup = .init(text: line.text, context: line.text) }
                Button("加入 AI 对话") { var request = context; request.quote = line.text; client.assistant = request }
                Button("复制") { UIPasteboard.general.string = line.text }
            }
            if player.mode == .both {
                if let result = player.translations[line.id], !result.isEmpty {
                    Text(result).font(.system(size: 15 * player.size)).lineSpacing(4).foregroundStyle(ReaderTheme.muted).textSelection(.enabled)
                }
                HStack {
                    if player.translations[line.id] == "" {
                        Button("✧ 重新翻译") { Task { await player.translate(line, client: client, retry: true) } }
                    }
                    Button("✧ 解析") { inspect(line) }
                }.font(.system(size: 13, weight: .medium)).frame(minHeight: 28)
                    .task { await player.translate(line, client: client) }
            }
        }
    }

    private func inspect(_ line: StudyLine?) {
        guard let line else { return }
        player.pause()
        focus = line
    }

    @ViewBuilder private var exercises: some View {
        Text(course.title).font(ReaderTheme.title(22))
        if player.page == .notes {
            if !marks.isEmpty {
                Text("标记的句子").font(.headline)
                ForEach(player.lines.filter { marks.contains($0.id) }) { line in
                    Button { player.replay(line) } label: {
                        Label(line.text, systemImage: "play.circle").multilineTextAlignment(.leading)
                    }
                }
            }
        } else {
            if let source = ReaderText.link(course.material.sourceLink) { Link("原文出处 ↗", destination: source) }
            if lesson.listeningPick?.id == course.id, let reason = lesson.listeningPick?.reason {
                Text("精听提示 · " + reason).readerCard()
            }
            Picker("训练难度", selection: $level) {
                Text("基础").tag("support"); Text("标准").tag("standard"); Text("进阶").tag("stretch")
            }.pickerStyle(.segmented).onChange(of: level) { _, value in
                UserDefaults.standard.set(value, forKey: client.storageKey + ".level")
            }
        }
        if let tier = lesson.levels[level] ?? lesson.levels["standard"] {
            StudyExercises(level: tier, material: course.material, extra: lesson.studyExtra, key: context.page,
                           notes: player.page == .notes, markCount: marks.count)
        }
    }


    private var footer: some View {
        VStack(spacing: 4) {
            Divider()
            if !folded {
                HStack(spacing: 0) {
                    Menu {
                        ForEach([0.6, 0.8, 1, 1.2, 1.5, 1.75, 2] as [Float], id: \.self) { speed in
                            Button(String(format: "%gx", speed)) { player.speed = speed }
                        }
                    } label: {
                        VStack(spacing: 5) {
                            Text(player.speed == 1 ? "1.0x" : String(format: "%gx", player.speed)).font(.headline).frame(height: 23)
                            Text("倍速")
                        }.frame(maxWidth: .infinity)
                    }
                    Menu {
                        Picker("播放模式", selection: $player.order) {
                            ForEach(CourseAudio.Order.allCases, id: \.self) { order in
                                Text(order.rawValue).tag(order).disabled(order == .sentence && !player.timed)
                            }
                        }
                    } label: { tool(player.order.rawValue, player.order == .sequence ? "repeat" : "repeat.1") }
                    Menu {
                        language
                        Picker("原文字号", selection: $player.size) {
                            Text("小").tag(CGFloat(0.9))
                            Text("标准").tag(CGFloat(1))
                            Text("大").tag(CGFloat(1.15))
                            Text("特大").tag(CGFloat(1.3))
                        }
                        Button("翻译当前整句") {
                            if let line = player.currentLine { client.lookup = .init(text: line.text, context: line.text) }
                        }
                        Button("听力练习与自评") { player.page = .practice }
                        Button("回到正在播放的句子") { player.page = .text; locate += 1 }
                    } label: { tool("阅读模式", "doc.text.magnifyingglass") }
                    Button { inspect(player.currentLine) } label: { tool("跟读原文", "mic") }
                    Button { client.wordsPresented = true } label: { tool("单词训练", "doc.text") }
                }.font(.system(size: 12)).padding(.top, 5)
                Slider(value: Binding(get: { player.time }, set: player.seek), in: 0...max(player.duration, 0.1))
                    .disabled(player.duration <= 0).scaleEffect(y: 0.78).frame(height: 23).padding(.horizontal, 10)
                HStack {
                    Button("段落定位 〉") { jump = true }
                    Spacer()
                    Text(CourseAudio.clock(player.time) + " / " + (player.duration == 0 ? "--:--" : CourseAudio.clock(player.duration))).monospacedDigit()
                }.font(.caption).padding(.horizontal, 10)
            }
            HStack {
                Button("播放列表", systemImage: "list.bullet", action: queue)
                Spacer()
                Button("上一句", systemImage: "backward.end.fill") { player.move(-1) }
                Spacer()
                Button { player.toggle() } label: {
                    Group {
                        if player.loading { ProgressView().tint(.white) }
                        else { Image(systemName: player.playing ? "pause.fill" : "play.fill") }
                    }.frame(width: 44, height: 44).foregroundStyle(.white).background(ReaderTheme.pine, in: Circle())
                }.accessibilityLabel(player.playing ? "暂停" : "播放")
                Spacer()
                Button("下一句", systemImage: "forward.end.fill") { player.move(1) }
                Spacer()
                Button(folded ? "展开播放工具" : "收起播放工具", systemImage: folded ? "chevron.up" : "chevron.down") { folded.toggle() }
            }.labelStyle(.iconOnly).font(.system(size: 19)).padding(.horizontal, 10).frame(height: 49)
        }.padding(.horizontal, 16).padding(.bottom, 6).foregroundStyle(ReaderTheme.pine).background(ReaderTheme.surface)
    }

    private func tool(_ label: String, _ icon: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 18)).frame(height: 23)
            Text(label).lineLimit(1).minimumScaleFactor(0.75)
        }.frame(maxWidth: .infinity)
    }
}

private struct SentenceFocus: View {
    @Environment(ReaderClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let player: CourseAudio
    let line: StudyLine
    let context: ReaderContext
    @State private var focus: Int?
    @State private var explanation = ""
    @State private var query: LookupRequest?
    @State private var explaining = false
    @State private var work: Task<Void,Never>?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(line.text).font(.custom("Georgia", size: 20)).lineSpacing(6).textSelection(.enabled)
                    if let translation = player.translations[line.id] { Text(translation).foregroundStyle(ReaderTheme.muted) }
                    HStack {
                        Button("重听整句") { focus = nil; player.replay(line) }
                        Spacer()
                        Button("0.6×") { player.replay(line, word: focus, rate: 0.6) }
                        Button("0.8×") { player.replay(line, word: focus, rate: 0.8) }
                        Button("原速") { player.replay(line, word: focus, rate: 1) }
                    }.buttonStyle(.bordered)
                    Text("点词精听").font(.headline)
                    LazyVGrid(columns: [.init(.adaptive(minimum: 80))]) {
                        ForEach(line.words.indices, id: \.self) { i in
                            Button {
                                focus = i
                                player.replay(line, word: i, rate: 0.7)
                            } label: {
                                Text(line.words[i]).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
                                    .readerButton(filled: focus == i)
                            }
                        }
                    }
                    HStack {
                        Button("查词翻译") { query = .init(text: focus.map { line.words[$0] } ?? line.text, context: line.text) }
                        Spacer()
                        Button("精听讲解") { explain() }.disabled(explaining)
                        Spacer()
                        Button("加入 AI 对话") {
                            var request = context
                            request.quote = line.text
                            dismiss()
                            client.assistant = request
                        }
                    }.font(.subheadline)
                    if !explanation.isEmpty { Text(explanation).lineSpacing(5).textSelection(.enabled) }
                }.padding()
            }
            .navigationTitle("跟读原文").navigationBarTitleDisplayMode(.inline)
            .background(ReaderTheme.canvas)
            .toolbar { Button("完成") { dismiss() } }
            .sheet(item: $query) { ReaderLookup(request: $0).environment(client) }
            .onDisappear { work?.cancel() }
        }.presentationDetents([.medium,.large])
    }

    private func explain() {
        struct Answer: Decodable { let answer: String }
        explaining = true
        explanation = "正在生成讲解…"
        work = Task {
            defer { explaining = false }
            do {
                let sentence = ReaderText.limited(line.text, to: 1200)
                let phrase = focus.map { line.words[$0] } ?? ReaderText.limited(sentence, to: 450)
                let answer: Answer = try await client.json("assistant", ["action": "appListen", "page": context.page,
                                                                         "phrase": phrase, "sentence": sentence])
                explanation = answer.answer
            } catch { if !Task.isCancelled { explanation = error.localizedDescription } }
        }
    }
}
