import Foundation

enum JournalScope: String, CaseIterable, Identifiable {
    case all, saved, news, domestic, world, tech, literature, places, art
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "全部"
        case .saved: "我的收藏"
        case .news: "热点新闻"
        case .domestic: "国内"
        case .world: "国际"
        case .tech: "科技资讯"
        case .literature: "文学赏析"
        case .places: "探索地球"
        case .art: "艺术美学"
        }
    }
    var route: String { self == .all ? "/today" : "/today/" + rawValue }
}

struct JournalPage: Decodable {
    let items: [JournalCard]
    let next: String?
}

struct JournalCard: Decodable, Identifiable, Hashable {
    let id, kind, title, source: String
    let summary, author, section, topic, language, journalAt, publishedAt: String?
    let coverFile, coverUrl, sourceUrl: String?
    let readingMinutes: Int?
    let fullText, newsBrief, newsLink, newsVideo, aiRecommended, guide, dateOnly: Bool?

    var day: String { String((journalAt ?? "").prefix(10)) }
    var label: String {
        let name = section == "文学赏析" ? topic ?? "文学赏析" : section ?? (kind == "news" ? "热点新闻" : "文学赏析")
        if newsVideo == true { return name + " · 视频" }
        if newsBrief == true { return name + " · 订阅简报" }
        if newsLink == true { return name + " · 摘要" }
        let suffix = aiRecommended == true ? (kind == "news" ? " · AI 分析" : " · AI 导读") : (guide == true ? " · 导读" : "")
        return name + (fullText == true ? " · 原文" : "") + suffix
    }
    var preview: String? {
        guard newsLink == true || aiRecommended == true || guide == true || section == "文学赏析",
              let summary, !summary.isEmpty, summary != title else { return nil }
        return summary
    }
    var byline: String {
        var fields = [String]()
        if let journalAt, dateOnly != true {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions.insert(.withFractionalSeconds)
            if let date = formatter.date(from: journalAt) ?? ISO8601DateFormatter().date(from: journalAt) {
                fields.append(PerspectiveDate.time(date))
            }
        }
        if let author, !author.isEmpty, author != source { fields.append(author) }
        fields.append(source)
        if language == "en" { fields.append("英文") }
        if let readingMinutes, readingMinutes > 0 { fields.append("\(readingMinutes) 分钟") }
        return fields.joined(separator: " · ")
    }
    var cover: String? {
        guard let coverFile, PerspectiveItem.isValidID(id),
              coverFile.range(of: #"\A[a-f0-9]{24}\.(jpg|png|gif|webp|avif)\z"#, options: .regularExpression) != nil else { return nil }
        return "data/covers/\(id)/\(coverFile)"
    }
}

struct JournalMark: Decodable {
    let id: String
    let vote, saved: Int
}
struct JournalMarks: Decodable { let states: [JournalMark] }
struct JournalSaved: Decodable {
    struct Entry: Decodable { let card: JournalCard; let vote: Int }
    let items: [Entry]
    let next: Int?
    let total: Int
}
struct JournalDetail: Decodable {
    struct Block: Decodable {
        let kind: String
        let text: String?
        let rows: [[String]]?
    }
    struct License: Decodable { let label, url: String? }
    let id: String
    let body, markdownHtml, commentary, language, sourceUrl, videoUrl, imageCredit, imageSource: String?
    let blocks: [Block]?
    let license: License?
    let card: JournalCard?
}

struct ReaderFeedback: Decodable, Identifiable {
    let seq: Int
    let created: Double
    let category, message: String
    let owner: String?
    var id: Int { seq }
}
struct FeedbackPage: Decodable { let items: [ReaderFeedback]; let next: Int? }

struct ReaderVoice: Decodable, Identifiable {
    let id, name, group, model: String
    let langs: [String]?
    var cloud: Bool { id.hasPrefix("aliyun:") }
}
struct ReaderVoices: Decodable { let voices: [ReaderVoice] }

struct ShelfTitle: Decodable, Identifiable, Hashable {
    let id, title: String
    let author, source, link, year: String?
    let chapter, chapters, segment: Int?
    let opened: Int?
    static func classic(_ id: String, _ title: String, _ author: String) -> ShelfTitle {
        Self(id: id, title: title, author: author, source: "Gutenberg", link: nil, year: nil,
             chapter: nil, chapters: nil, segment: nil, opened: nil)
    }
    var sourceLabel: String {
        ["Gutenberg": "古登堡计划", "Wikisource": "维基文库", "Haodoo": "好读 · 第三方收录", "Personal": "个人导入",
         "ZLibrary": "Z-Library", "Douban": "豆瓣阅读", "GitHub": "GitHub · 第三方收录", "Standard Ebooks": "Standard Ebooks"][source ?? ""] ?? "HarborLibrary · 第三方收录"
    }
}
struct ReaderShelf: Decodable {
    struct Last: Decodable { let id, chapterName: String; let finished: Int }
    let books: [ShelfTitle]
    let lastPlayed: Last?
    let online: CatalogSession?
}
struct ShelfSearch: Decodable { let results, previews: [ShelfTitle]? }
struct ShelfBook: Decodable {
    let id, title, ticket, voice: String
    let chapters: [String]
    let chapter, segment: Int
    let fraction, rate: Double
    let voices: [ReaderVoice]
}
struct ShelfChapter: Decodable { let chapter: Int; let segments: [String] }
struct BookUpload: Decodable { let id, upload: String?; let next: Int? }

struct ReaderFile: Decodable, Identifiable, Hashable {
    let ref, title, kind: String
    var id: String { ref }
    var symbol: String {
        switch kind {
        case "directory": "folder"
        case "image": "photo"
        case "audio": "music.note"
        case "video": "film"
        default: "doc.text"
        }
    }
}
struct ReaderDirectory: Decodable {
    let current: ReaderFile?
    let breadcrumbs, entries: [ReaderFile]
}
struct ReaderDocument: Decodable { let content: String; let truncated: Bool }

struct StudyText: Decodable {
    let en: String
    let zh: String?
}
struct StudyExercise: Decodable { let question, answer: StudyText }
struct StudyMaterial: Decodable {
    let title, audioTitle, videoTitle, intro: StudyText?
    let estimatedLevel, audioSource, videoSource: String?
    let source, sourceUrl, audioSourceUrl, videoSourceUrl, url, audioFile, videoFile: String?
    let audioUrl, transcriptUrl, audioEmbedUrl, videoEmbedUrl: String?
    let transcript: [String]?
    let tasks, questions, answers: [StudyText]?
    let extraExercises: [StudyExercise]?
    var heading: String { (title ?? audioTitle ?? videoTitle)?.en ?? "Listening practice" }
    var sourceLink: String? { url ?? sourceUrl ?? audioSourceUrl ?? videoSourceUrl }
}
struct DailyLesson: Decodable, Identifiable {
    struct Word: Decodable { let term: String; let meaning, example: StudyText }
    struct Level: Decodable {
        let level: String?
        let listening: StudyMaterial
        let vocabulary: [Word]?
        let plan: [StudyText]?
        let checkpoint: StudyText?
    }
    struct Extra: Decodable { let level: String?; let listening: StudyMaterial }
    struct Practice: Decodable {
        struct Tip: Decodable { let title, explanation, example: StudyText }
        struct Formation: Decodable { let form: String; let meaning, example: StudyText }
        let tip: Tip?
        let wordFormation: Formation?
        let drill: StudyExercise?
    }
    let date: String
    let day: Int
    let levels: [String: Level]
    let media: StudyMaterial?
    let listeningPick: LessonPlayback.Pick?
    let listeningExtras: [Extra]?
    let studyExtra: Practice?
    var id: String { date }

    struct Course: Identifiable {
        let id: String
        let label: String
        let material: StudyMaterial
        var title: String {
            if id == "local" { return (material.title ?? material.audioTitle ?? material.videoTitle)?.zh ?? material.heading }
            return material.heading
        }
        var level: String? { ["A1","A2","B1","B2","C1","C2"].contains(label) ? label : nil }
        var difficulty: String {
            let labels = ["A1":"入门","A2":"基础","B1":"中级","B2":"进阶","C1":"高级","C2":"精通"]
            guard let level else { return "" }
            return (id == "local" ? "预估 " : "") + level + " " + (labels[level] ?? "")
        }
        func recording(_ playback: LessonPlayback?) -> LessonPlayback.Clip? {
            let source = id == "local" ? (material.sourceUrl ?? material.audioSourceUrl ?? material.videoSourceUrl) : material.audioUrl
            guard let source, let track = playback?.clips[source],
                  material.audioFile == nil || material.audioFile == track.audioFile else { return nil }
            return track
        }
        func audioFile(_ playback: LessonPlayback?) -> String? { material.audioFile ?? recording(playback)?.audioFile }
        var directAudio: URL? {
            guard let url = ReaderText.link(material.audioUrl), ["elllo.org","www.elllo.org"].contains(url.host),
                  !url.path.lowercased().contains("/ana/") else { return nil }
            return url
        }
    }

    func preferredCourse(level: String, saved: String?, playback: LessonPlayback?) -> String {
        let options = courses
        for id in [saved, listeningPick?.id, playback?.pick?.id].compactMap({ $0 }) {
            if options.contains(where: { $0.id == id }) { return id }
        }
        let dialogues = options.filter { $0.id != "local" }
        let timed = dialogues.filter { !(playback?.clips[$0.material.audioUrl ?? ""]?.times ?? []).isEmpty }
        let pool = timed.isEmpty ? dialogues.filter { $0.material.audioUrl != nil } : timed
        if let match = pool.first(where: { $0.id == level }) { return match.id }
        if !pool.isEmpty { return pool[max(0, day - 1) % pool.count].id }
        return options.first?.id ?? level
    }

    var courses: [Course] {
        var result: [Course] = []
        if let media { result.append(Course(id: "local", label: media.estimatedLevel ?? "", material: media)) }
        var seen = Set<String>()
        func add(_ id: String, _ label: String, _ material: StudyMaterial) {
            if let url = material.url, !seen.insert(url).inserted { return }
            result.append(Course(id: id, label: label, material: material))
        }
        for (id, label) in [("support", "基础"), ("standard", "标准"), ("stretch", "进阶")] {
            if let level = levels[id] { add(id, level.level ?? label, level.listening) }
        }
        for (i, item) in (listeningExtras ?? []).enumerated() {
            add("extra-" + String(i), item.level ?? "", item.listening)
        }
        return result
    }
}
struct LessonPlayback: Decodable {
    struct Pick: Decodable { let id, reason: String }
    struct Clip: Decodable {
        let audioFile: String
        let times: [[Int]?]?
    }
    let clips: [String: Clip]
    let pick: Pick?
}
struct ReaderDefinition: Codable, Identifiable {
    let word: String
    let phonetic: String?
    let meanings: [String]
    var english: [String] { meanings.filter { !$0.isEmpty && $0.range(of: #"\p{Han}"#, options: .regularExpression) == nil } }
    var id: String { word.lowercased() }
}
struct ReaderStudy: Codable {
    struct Entry: Codable, Identifiable {
        var definition: ReaderDefinition
        var reviewed: Date?
        let context: String
        var attempts = 0
        var correct = 0
        var id: String { definition.id }
    }
    var words: [Entry] = []
    var notes: [String: String] = [:]
    var scores: [String: Int] = [:]
    var markedLines: [String: Set<Int>]?
    var completed: Set<String> = []
    var favorites: Set<String> = []
}

struct ReaderThread: Decodable {
    struct Model: Decodable, Identifiable { let id: String; let efforts: [String]; let search: Bool; let fast: Bool? }
    struct Turn: Decodable {
        let question, answerHtml: String
        let selections: [String]?
        let model: String?
        let searched: Bool?
        let effort, requestedModel, requestedEffort: String?
    }
    let version: String
    let configured, busy: Bool
    let fallbackModel: String?
    let models: [Model]
    let turns: [Turn]
}

struct TranslationSegment {
    let index: Int
    let text: String
    let last: Bool

    // The article endpoint counts UTF-16 code units across the entire request.
    static func batches(_ paragraphs: [(Int, String)]) -> [[Self]] {
        var result = [[Self]]()
        var batch = [Self]()
        var length = 0
        for (index, text) in paragraphs {
            let parts = ReaderText.chunks(text, limit: 1000).filter {
                $0.range(of: "[a-zA-Z]", options: .regularExpression) != nil
            }
            for (i, part) in parts.enumerated() {
                if batch.count == 12 || length + part.utf16.count > 1000 {
                    result.append(batch)
                    batch = []
                    length = 0
                }
                batch.append(Self(index: index, text: part, last: i == parts.count - 1))
                length += part.utf16.count
            }
        }
        if !batch.isEmpty { result.append(batch) }
        return result
    }
}

enum ReaderText {
    static func link(_ string: String?) -> URL? {
        guard let string, let url = URL(string: string), url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static func endpoint(_ route: String, origin: URL) -> URL? {
        guard !route.isEmpty, !route.hasPrefix("/"), !route.contains("#"),
              let url = URL(string: route, relativeTo: PerspectiveSite(origin: origin).home)?.absoluteURL,
              url.scheme == "https", url.host == origin.host, url.port == origin.port,
              url.user == nil, url.password == nil,
              url.path.hasPrefix("/venus_perspective/") else { return nil }
        let path = route.prefix { $0 != "?" }
        for component in path.split(separator: "/", omittingEmptySubsequences: false) {
            guard let decoded = component.removingPercentEncoding, !decoded.isEmpty, decoded != ".", decoded != "..",
                  !decoded.contains("/"), !decoded.contains("\\") else { return nil }
        }
        return url
    }

    static func limited(_ text: String, to limit: Int) -> String {
        guard text.utf16.count > limit else { return text }
        var count = 0
        return String(text.prefix { count += $0.utf16.count; return count <= limit })
    }

    static func chunks(_ text: String, limit: Int) -> [String] {
        var parts: [String] = []
        var part = ""
        var count = 0
        for char in text {
            let n = char.utf16.count
            if count + n > limit || char.isNewline {
                if !part.isEmpty { parts.append(part) }
                part = ""; count = 0
            }
            if !char.isNewline, n <= limit {
                part.append(char)
                count += n
                if count >= limit / 2 && "。！？.!?；;".contains(char) {
                    parts.append(part); part = ""; count = 0
                }
            }
        }
        if !part.isEmpty { parts.append(part) }
        return parts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    static func redacted(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)\bsk-[\w.-]{16,}|Bearer\s+[\w.~+/=-]+|(?:api[_-]?key|password|access[_-]?token|client[_-]?secret|authorization|cookie|密码|密钥)["']?\s*[:=：]\s*[^\r\n]+"#, with: "[已隐藏]", options: .regularExpression)
    }
}

struct StudyLine: Identifiable {
    let id: Int
    let text: String
    let offset: Int
    let words: [String]

    static func lines(_ transcript: [String]) -> [StudyLine] {
        var offset = 0
        let regex = try! NSRegularExpression(pattern: #"[A-Za-z0-9]+(?:['’][A-Za-z0-9]+)*"#)
        return transcript.enumerated().map { i, text in
            let tokens = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
                .compactMap { Range($0.range, in: text).map { String(text[$0]) } }
            defer { offset += tokens.count }
            return Self(id: i, text: text, offset: offset, words: tokens)
        }
    }

    func window(_ times: [[Int]?], word: Int? = nil) -> ClosedRange<Double>? {
        let start = offset + (word ?? 0)
        let count = word == nil ? words.count : 1
        guard count > 0, start >= 0, start + count <= times.count else { return nil }
        let matches = times[start..<(start + count)].compactMap { $0 }.filter { $0.count == 2 && $0[0] >= 0 && $0[1] > $0[0] }
        guard matches.count * 2 >= count, let first = matches.first?.first, let last = matches.last?.last,
              last > first, last - first <= min(90000, count * 1500 + 500) else { return nil }
        return Double(first) / 1000...Double(last) / 1000
    }
}

struct CatalogSession: Decodable {
    struct Quota: Decodable { let remaining, daily: Int }
    let version: String
    let expires: Double?
    let guestToday: Int?
    let quota: Quota?

    var label: String {
        if expires == nil { return "游客 · 今日已下载 \(guestToday ?? 0) 本" }
        if let quota { return "个人 · 剩余 \(quota.remaining) / \(quota.daily) 本" }
        return "个人账号 · 查询额度"
    }
}

struct CatalogEdition: Decodable, Identifiable {
    let id: Int
    let title: String
    let author, format, year, publisher, link, reason, offer, owned: String?
}
struct CatalogPage: Decodable {
    let records: [CatalogEdition]
    let online: CatalogSession?
}

struct VocabularyQuestion {
    let id: String
    let word: String
    let answer: String
    let options: [String]

    init?(_ entries: [ReaderStudy.Entry], excluding previous: String? = nil) {
        let eligible = entries.reversed().filter { !$0.definition.english.isEmpty }
        let others = eligible.filter { $0.id != previous }
        guard let entry = (others.isEmpty ? eligible : others).min(by: {
            ($0.reviewed ?? .distantPast) < ($1.reviewed ?? .distantPast)
        }), let meaning = entry.definition.english.first else { return nil }
        id = entry.id
        word = entry.definition.word
        answer = meaning
        func key(_ value: String) -> String {
            value.lowercased().replacingOccurrences(of: #"^[a-z.]+\s+"#, with: "", options: .regularExpression)
                .filter { $0.isLetter || $0.isNumber }
        }
        var keys = entry.definition.english.map(key).filter { !$0.isEmpty }
        var choices = [meaning]
        let spare = ["arrange a meeting", "send mail to a new address", "take a short walk",
                     "a daily habit", "promise to help", "answer a question"]
        for candidate in entries.compactMap({ $0.definition.english.first }) + spare {
            let normalized = key(candidate)
            guard !normalized.isEmpty, !keys.contains(where: { $0.contains(normalized) || normalized.contains($0) }) else { continue }
            keys.append(normalized)
            choices.append(candidate)
            if choices.count == 4 { break }
        }
        options = choices.shuffled()
    }
}
