import Foundation

enum PerspectiveKind: String, Codable, CaseIterable {
    case news, article, poem

    var title: String {
        switch self {
        case .news: "热点新闻"
        case .article: "好文"
        case .poem: "诗歌"
        }
    }

    var symbol: String {
        switch self {
        case .news: "newspaper"
        case .article: "book"
        case .poem: "feather"
        }
    }
}

struct PerspectiveItem: Codable, Identifiable {
    let id: String
    let kind: PerspectiveKind
    let title: String
    let summary: String
    let source: String
    let author: String?
    let coverUrl: URL?
    let readingMinutes: Int?
    var section: String? = nil
    var coverFile: String? = nil

    var metadata: String {
        [author, source, readingMinutes.map { "\($0) 分钟" }].compactMap { $0 }.joined(separator: " · ")
    }

    static func isValidID(_ id: String) -> Bool {
        id.range(of: #"\A[A-Za-z0-9_-]{1,64}\z"#, options: .regularExpression) != nil
    }
}

struct PerspectiveFeed: Codable {
    let editionDate: String
    let updatedAt: Date
    let featuredId: String?
    let items: [PerspectiveItem]

    var featured: PerspectiveItem? {
        guard let featuredId else { return nil }
        return items.first { $0.id == featuredId }
    }

    var isToday: Bool { editionDate == PerspectiveDate.edition() }
}

struct PerspectiveDetail: Codable {
    let id: String
    let body: String?
    let sourceUrl: URL?
}

enum PerspectiveDate {
    static let timeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3_600)!

    private static let editionFormatter = formatter("yyyy-MM-dd", locale: "en_US_POSIX")
    private static let headerFormatter = formatter("M月d日 · EEEE", locale: "zh_CN")
    private static let timeFormatter = formatter("HH:mm", locale: "en_US_POSIX")

    static func edition(_ date: Date = .now) -> String {
        editionFormatter.string(from: date)
    }

    static func heading(for edition: String) -> String {
        editionFormatter.date(from: edition).map { headerFormatter.string(from: $0) } ?? edition
    }

    static func isValidEdition(_ edition: String) -> Bool {
        guard let date = editionFormatter.date(from: edition) else { return false }
        return Self.edition(date) == edition
    }

    static func time(_ date: Date) -> String { timeFormatter.string(from: date) }

    private static func formatter(_ format: String, locale: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }
}

enum PerspectivePreview {
    static let feed = PerspectiveFeed(
        editionDate: PerspectiveDate.edition(),
        updatedAt: Date(),
        featuredId: "preview-river",
        items: [
            PerspectiveItem(id: "preview-river", kind: .article, title: "一条河，如何改变一座城？",
                            summary: "从防洪工程到步行绿道，沿着一段河岸读懂城市的变化。",
                            source: "视角编辑部", author: nil, coverUrl: nil, readingMinutes: 4),
            PerspectiveItem(id: "preview-heat", kind: .news, title: "给街道降温，可以从哪里开始？",
                            summary: "树荫、路面和公交站，一起决定了行人能不能凉快一点。",
                            source: "城市观察", author: nil, coverUrl: nil, readingMinutes: 3),
            PerspectiveItem(id: "preview-books", kind: .article, title: "在街角，留一盏灯",
                            summary: "关于一间社区书店，以及那些选择走进去的人。",
                            source: "视角编辑部", author: nil, coverUrl: nil, readingMinutes: 5),
            PerspectiveItem(id: "preview-poem", kind: .poem, title: "山居秋暝",
                            summary: "明月松间照，清泉石上流。",
                            source: "唐诗", author: "王维", coverUrl: nil, readingMinutes: nil)
        ]
    )

    static let covers = ["preview-river": "PerspectivePreviewRiver", "preview-books": "PerspectivePreviewBookshop"]

    static func detail(for id: String) -> PerspectiveDetail? {
        let body: String
        switch id {
        case "preview-river":
            body = """
            早晨经过河岸，最先出现的不是跑步的人，而是推着自行车的老人。他停下来，等水面上的光变亮。多年以前，同一段河岸几乎没有可以停留的地方。

            河岸的改变，往往从重新为水留出空间开始。缓坡和湿地在雨季可以承接上涨的河水，在平日又能把散步的小路拉近水边。人们因此多了一条去市场、学校和地铁站的路。

            衡量一段河岸是否改得好，可以看看傍晚还有多少人愿意停下来。有人绕道买一杯茶，有人在台阶上等朋友。城里的日常，就是从这些多出来的几分钟里长出来的。
            """
        case "preview-heat":
            body = """
            同一条街上，有树荫的一侧和无遮挡的一侧，走起来是两种感受。看一条路热不热，可以从行人最常等候的地方开始，包括公交站、人行横道和学校门口。

            给站台加一道遮阳棚，通常比等树冠长成更快。能拦住西晒的树木，则需要更长的养护时间。把两者放进同一张街道图里，就能看见哪些地方现在可以改善，哪些地方值得提前种下几年后的树荫。
            """
        case "preview-books":
            body = """
            天色暗下来以后，书店的窗子比街灯亮得更早。常来的客人知道，靠窗的座位旁边有一摞店主刚读完的书，夹在里面的小纸条可以随手带走。

            一间小书店给社区添了一个允许人慢下来的地方。有人到这里挑一本书，也有人只是等雨停。推开门，屋里总有几把空椅子。
            """
        case "preview-poem":
            body = """
            空山新雨后，天气晚来秋。
            明月松间照，清泉石上流。
            竹喧归浣女，莲动下渔舟。
            随意春芳歇，王孙自可留。
            """
        default: return nil
        }
        return PerspectiveDetail(id: id, body: body, sourceUrl: nil)
    }
}
