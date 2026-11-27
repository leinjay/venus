import Foundation

/// Feed the same conversation back to the model, including early instructions.
/// Long histories keep early excerpts plus the most recent complete turns.
enum TaskConversationMemory {
    static func context(_ messages: [TaskMessage], budget: Int = 16_000) -> String {
        guard budget > 0 else { return "" }
        let completed = messages.filter { $0.state == nil || $0.state == .complete }
        let lines = completed.map { message in
            let images = message.images?.count ?? 0
            let attachment = images > 0 ? "（附 \(images) 张图片）" : ""
            return (message.isUser ? "用户：" : "助手：") + message.text + attachment
        }
        let full = lines.joined(separator: "\n")
        if full.count <= budget { return full }
        let recentBudget = budget * 2 / 3
        var recent: [String] = [], used = 0
        var split = lines.count
        for index in lines.indices.reversed() {
            let line = lines[index]
            guard used + line.count + 1 <= recentBudget else { break }
            recent.insert(line, at: 0); used += line.count + 1; split = index
        }
        if recent.isEmpty, let last = lines.last {
            recent = [String(last.prefix(recentBudget))]; split = lines.count - 1
        }
        let separator = "\n最近对话：\n"
        let header = "较早对话摘录（节选；不完整之处先询问，不重放旧修改）：\n"
        let remaining = max(0, budget - recent.joined(separator: "\n").count - separator.count - header.count)
        let early = lines.prefix(split).map { String($0.prefix(240)) }.joined(separator: "\n")
        return String((header + String(early.prefix(remaining)) + separator + recent.joined(separator: "\n")).prefix(budget))
    }
}
