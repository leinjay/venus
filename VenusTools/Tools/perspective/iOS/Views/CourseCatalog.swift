import SwiftUI
import AVFoundation
import Combine

struct EnglishTraining: View {
    @Environment(ReaderClient.self) private var client
    @Environment(\.readerActive) private var active
    @State private var player = CourseAudio()
    @State private var lessons = [DailyLesson]()
    @State private var lesson: DailyLesson?
    @State private var replay: LessonPlayback?
    @State private var clip = ""
    @State private var filter = 0
    @State private var sort = 0
    @State private var queue = false
    @State private var reading = false
    @State private var error: String?
    @State private var loading = false
    @State private var generation = UUID()
    @State private var opening: Task<Void, Never>?
    @State private var level = "standard"
    private let tabs = ["全部课程", "同步精听", "ELLLO 对话", "国家公园"]
    private let sorts = ["推荐排序", "短篇优先", "长篇优先", "标题排序"]
    private var all: [DailyLesson.Course] {
        guard let lesson else { return [] }
        var list = lesson.courses
        let preferred = lesson.preferredCourse(level: level, saved: nil, playback: replay)
        if let i = list.firstIndex(where: { $0.id == preferred }) { list.insert(list.remove(at: i), at: 0) }
        return list
    }
    private var current: DailyLesson.Course? { all.first { $0.id == clip } }
    private var day: String { lesson?.date ?? "" }
    private var context: ReaderContext {
        let path = "/english/\(day)?level=\(level)" + (reading ? "&clip=\(clip)" : "")
        let transcript = current?.material.transcript?.joined(separator: "\n") ?? ""
        return ReaderContext(route: path, title: reading ? current?.title ?? "每日英语精听" : "每日英语精听",
                             text: reading ? transcript : all.map(\.title).joined(separator: "\n"))
    }
    private func matches(_ course: DailyLesson.Course, _ tab: Int) -> Bool {
        switch tab {
        case 1: course.recording(replay)?.times?.contains(where: { $0 != nil }) == true
        case 2: course.id != "local"
        case 3: course.id == "local"
        default: true
        }
    }
    private var courses: [DailyLesson.Course] {
        var result = all.filter { matches($0, filter) }
        switch sort {
        case 1: result.sort { $0.words < $1.words }
        case 2: result.sort { $0.words > $1.words }
        case 3: result.sort { $0.material.heading.localizedCaseInsensitiveCompare($1.material.heading) == .orderedAscending }
        default: break
        }
        return result
    }
    private var playlist: [DailyLesson.Course] { courses.contains { $0.id == clip } ? courses : all }

    var body: some View {
        ZStack {
            catalog.opacity(reading ? 0 : 1).allowsHitTesting(!reading).accessibilityHidden(reading)
            if reading, let current, let lesson {
                CoursePlayer(player: player, lesson: lesson, course: current, context: context, level: $level,
                             back: { reading = false }, queue: { queue = true })
                    .id(context.page)
                    .pageSwipeExcluded()
            }
        }
        .background(ReaderTheme.canvas)
        .task(id: client.refresh) { if active { await load() } }
        .onChange(of: active) { _, visible in if !visible { player.pause() } }
        .onChange(of: player.finished) { _, _ in
            guard active, let i = playlist.firstIndex(where: { $0.id == clip }),
                  let next = playlist.dropFirst(i + 1).first(where: { $0.audioFile(replay) != nil || $0.directAudio != nil }) else { return }
            select(next, show: reading, play: true)
        }
        .onDisappear { player.pause() }
        .sheet(isPresented: $queue) {
            NavigationStack {
                List(playlist) { course in
                    Button { queue = false; select(course, show: true, play: player.playing) } label: {
                        HStack(spacing: 12) {
                            course.cover.frame(width: 58, height: 42)
                            VStack(alignment: .leading) {
                                Text(course.title).font(.headline)
                                Text(details(course)).font(.caption)
                            }
                            Spacer()
                            if course.id == clip { Image(systemName: "headphones") }
                        }
                    }.listRowBackground(ReaderTheme.surface)
                }.scrollContentBackground(.hidden).background(ReaderTheme.canvas)
                    .navigationTitle("播放列表").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("关闭") { queue = false } }
            }.presentationDetents([.medium, .large])
        }
    }

    private var catalog: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                HStack(spacing: 15) {
                    Button("返回今日期刊", systemImage: "chevron.left") { client.section = .today }
                        .labelStyle(.iconOnly).frame(width: 20, height: 40)
                    Text("每日英语精听").font(ReaderTheme.title(28)).foregroundStyle(ReaderTheme.pineDark)
                }.padding(.top, 16)
                HStack(spacing: 9) {
                    Label("\(all.count) 节课", systemImage: "headphones")
                    Menu {
                        ForEach(lessons) { item in
                            Button {
                                opening?.cancel()
                                opening = Task { await load(item) }
                            } label: {
                                if item.date == day { Label(item.date, systemImage: "checkmark") }
                                else { Text(item.date) }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "calendar")
                            Text((day == PerspectiveDate.edition() ? "今天 · " : "") + PerspectiveDate.heading(for: day).components(separatedBy: " · ").first!)
                            Image(systemName: "chevron.right").font(.caption2)
                        }.readerButton(height: 36)
                    }
                    Spacer(minLength: 0)
                    Button { client.assistant = context } label: {
                        Text("✧ AI 助手").fontWeight(.semibold).padding(.horizontal, 11).frame(height: 36)
                            .background(ReaderTheme.sage, in: .rect(cornerRadius: 8))
                    }
                }.font(.system(size: 13.5)).foregroundStyle(ReaderTheme.pine).padding(.top, 12).padding(.bottom, 13)
                ReaderTheme.pine.frame(height: 2)
                Section {
                    if let error { ReaderRetry(message: error) { await load() }.padding(.top, 16) }
                    if loading { ProgressView().padding().frame(maxWidth: .infinity) }
                    ForEach(courses) { course in
                        row(course)
                        Divider()
                    }
                } header: { toolbar }
            }.padding(.horizontal, 16).frame(maxWidth: 800).frame(maxWidth: .infinity)
        }
        .refreshable { await load() }
        .safeAreaInset(edge: .bottom, spacing: 0) { if let current { mini(current) } }
    }

    private var toolbar: some View {
        VStack(spacing: 9) {
            HStack(spacing: 23) {
                Menu {
                    Picker("排序", selection: $sort) {
                        ForEach(sorts.indices, id: \.self) { Text(sorts[$0]).tag($0) }
                    }
                } label: { Label(sorts[sort], systemImage: "text.line.first.and.arrowtriangle.forward") }
                if let link = URL(string: RemoteAPI.origin + "/venus_perspective/#/english/" + day) {
                    ShareLink(item: link) { Label("分享", systemImage: "square.and.arrow.up") }
                }
                Spacer(minLength: 0)
                let saved = client.study.favorites.contains(day)
                Button {
                    if saved { client.study.favorites.remove(day) } else { client.study.favorites.insert(day) }
                } label: { Text(saved ? "✓ 已收藏" : "＋ 收藏").readerButton(filled: true, height: 36) }.disabled(day.isEmpty)
            }.font(.system(size: 14, weight: .semibold))
            HStack(spacing: 4) {
                ScrollView(.horizontal) {
                    HStack(spacing: 2) {
                        ForEach(tabs.indices, id: \.self) { i in
                            if i == 0 || all.contains(where: { matches($0, i) }) {
                                Button { filter = i } label: {
                                    Text(tabs[i]).font(.system(size: 12.5, weight: .semibold))
                                        .fixedSize().padding(.horizontal, 6).frame(height: 36)
                                        .foregroundStyle(i == filter ? .white : ReaderTheme.muted)
                                        .background(i == filter ? ReaderTheme.pine : .clear, in: Capsule())
                                }.buttonStyle(ScrollTapButtonStyle())
                            }
                        }
                    }
                }.scrollIndicators(.hidden).pageSwipeExcluded()
                Menu {
                    Button("我的生词本") { client.wordsPresented = true }
                    Button("查词翻译") { client.lookup = .init(text: "", context: context.text) }
                    Button("听力训练") { reading = current != nil; player.page = .practice }
                    Menu("收藏的课程") {
                        ForEach(lessons.filter { client.study.favorites.contains($0.date) }) { item in
                            Button(item.date) { opening?.cancel(); opening = Task { await load(item) } }
                        }
                    }
                } label: { Image(systemName: "line.3.horizontal.decrease").frame(width: 34, height: 36) }
                    .accessibilityLabel("课程选项")
            }
        }.padding(.vertical, 10).foregroundStyle(ReaderTheme.pine).background(ReaderTheme.canvas)
            .overlay(alignment: .bottom) { Divider() }
    }

    private func details(_ course: DailyLesson.Course) -> String {
        let local = course.audioFile(replay) != nil || course.directAudio != nil
        let kind = local ? "原声音频" : course.material.videoFile != nil ? "视频" :
            course.material.audioEmbedUrl != nil || course.material.videoEmbedUrl != nil ? "原站播放" : "原文阅读"
        let duration = course.id == player.clip && player.duration > 0 ? CourseAudio.clock(player.duration) : kind
        return duration + (course.words > 0 ? "　|　\(course.words) 词" : "")
    }

    private func row(_ course: DailyLesson.Course) -> some View {
        HStack(spacing: 10) {
            Button { select(course) } label: {
                HStack(spacing: 11) {
                    course.cover.frame(width: 73, height: 52)
                    VStack(alignment: .leading, spacing: 6) {
                        (Text(course.difficulty).font(.system(size: 11, weight: .bold)).foregroundColor(course.badgeColor) +
                         Text(course.difficulty.isEmpty ? "" : "  ") +
                         Text(course.title).font(.custom("Georgia-Bold", size: 16)).foregroundColor(course.id == clip ? Color(hex: 0x9a4b13) : ReaderTheme.pineDark))
                            .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                        Text(details(course)).font(.system(size: 13))
                        HStack(spacing: 6) {
                            Text(day)
                            Text(course.id == "local" ? "国家公园" : course.material.source ?? "英语对话").lineLimit(1)
                            if matches(course, 1) { Image(systemName: "headphones"); Text("同步精听") }
                        }.font(.system(size: 12)).minimumScaleFactor(0.75)
                    }.foregroundStyle(ReaderTheme.muted)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(ScrollTapButtonStyle())
            if let file = course.audioFile(replay) { CourseDownload(file: file, title: course.material.heading) }
            else {
                Button { select(course) } label: { Image(systemName: "chevron.right").frame(width: 36, height: 44) }
                    .buttonStyle(ScrollTapButtonStyle())
                    .accessibilityLabel("打开课程")
            }
        }.padding(.vertical, 15).frame(minHeight: 94)
    }

    private func mini(_ course: DailyLesson.Course) -> some View {
        HStack(spacing: 12) {
            Button { player.toggle() } label: {
                ZStack {
                    course.cover.frame(width: 44, height: 44).clipShape(Circle()).brightness(-0.13)
                    if player.loading { ProgressView().tint(.white) }
                    else { Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.title3) }
                }
            }.accessibilityLabel(player.playing ? "暂停" : "播放")
            Button { reading = true } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 4) {
                        Text(course.difficulty).font(.system(size: 11, weight: .bold))
                        Text(course.title).font(.system(size: 14, weight: .bold))
                    }
                    Text(player.currentLine?.text ?? course.material.source ?? "").font(.caption).opacity(0.9)
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            Button { queue = true } label: { Image(systemName: "list.bullet").frame(width: 36, height: 44) }
                .accessibilityLabel("播放列表")
        }.buttonStyle(ScrollTapButtonStyle()).foregroundStyle(.white).padding(.horizontal, 11).frame(height: 60)
            .background(ReaderTheme.pineDark, in: .rect(cornerRadius: 15))
            .shadow(color: .black.opacity(0.16), radius: 10, y: 4).padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func load(_ chosen: DailyLesson? = nil) async {
        let id = UUID()
        generation = id
        loading = true
        error = nil
        defer { if generation == id { loading = false } }
        do {
            if chosen == nil {
                let data: [DailyLesson] = try await client.json("data/lessons")
                guard id == generation else { return }
                lessons = data.filter { $0.date <= PerspectiveDate.edition() && $0.levels["standard"] != nil }.sorted { $0.date > $1.date }
            }
            let saved = client.storageKey + ".lesson"
            let preferred = day.isEmpty ? UserDefaults.standard.string(forKey: saved) : day
            guard let chosen = chosen ?? lessons.first(where: { $0.date == preferred }) ?? lessons.first else {
                error = "暂无已发布课程"; return
            }
            let data: LessonPlayback? = try? await client.json("listening/" + chosen.date)
            guard !Task.isCancelled && id == generation else { return }
            if day != chosen.date { filter = 0; sort = 0; reading = false }
            lesson = chosen
            replay = data
            UserDefaults.standard.set(day, forKey: saved)
            level = UserDefaults.standard.string(forKey: client.storageKey + ".level") ?? "standard"
            let last = UserDefaults.standard.string(forKey: client.storageKey + ".course." + day)
            clip = chosen.preferredCourse(level: level, saved: last, playback: replay)
            if let current { player.configure(course: current, date: day, replay: data, client: client) }
        } catch { if !Task.isCancelled, id == generation { self.error = error.localizedDescription } }
    }

    private func select(_ item: DailyLesson.Course, show: Bool = true, play: Bool = false) {
        clip = item.id
        UserDefaults.standard.set(clip, forKey: client.storageKey + ".course." + day)
        player.configure(course: item, date: day, replay: replay, client: client)
        reading = show
        if play && !player.playing { player.toggle() }
    }
}

extension DailyLesson.Course {
    var badgeColor: Color {
        if label.hasPrefix("A") { return ReaderTheme.pine }
        if label == "B1" { return Color(hex: 0x285b78) }
        return Color(hex: 0x8c480d)
    }
    var words: Int {
        material.transcript?.joined(separator: " ").split(whereSeparator: \.isWhitespace).count ?? 0
    }
    var cover: some View {
        Image("Course-" + (id.hasPrefix("extra-") ? "extra" : id))
            .resizable().scaledToFill().clipShape(.rect(cornerRadius: 7))
    }
}

private struct CourseDownload: View {
    @Environment(ReaderClient.self) private var client
    let file: String
    let title: String
    @State private var url: URL?
    @State private var working = false
    @State private var sharing = false
    var body: some View {
        Button {
            if url != nil { sharing = true } else { working = true }
        } label: {
            if working { ProgressView() }
            else { Image(systemName: "arrow.down.circle").font(.system(size: 19)).frame(width: 36, height: 44) }
        }.buttonStyle(ScrollTapButtonStyle()).accessibilityLabel("下载音频 · " + title).disabled(working)
            .task(id: working) {
                guard working else { return }
                defer { working = false }
                do { url = try await client.download("media/" + file); sharing = true }
                catch { client.report(error) }
            }
            .sheet(isPresented: $sharing, onDismiss: clear) {
                if let url { CourseShare(url: url).presentationDetents([.medium,.large]) }
            }
            .onDisappear { if !sharing { clear() } }
    }
    private func clear() { if let url { try? FileManager.default.removeItem(at: url) }; url = nil }
}

private struct CourseShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
