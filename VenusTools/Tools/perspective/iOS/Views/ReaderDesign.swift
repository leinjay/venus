import SwiftUI

enum ReaderTheme {
    static var canvas: Color { AppTheme.canvas }
    static var surface: Color { AppTheme.surface }
    static var ink: Color { AppTheme.ink }
    static var pine: Color { AppTheme.pine }
    static var pineDark: Color { AppTheme.pineDark }
    static var muted: Color { AppTheme.ink.opacity(0.72) }
    static var sage: Color { AppTheme.sage }
    static var line: Color { AppTheme.line }
    static var assistant: Color { AppTheme.pineDark }

    static func title(_ size: CGFloat) -> Font {
        .system(size: size, weight: .bold, design: .serif)
    }

    static func date(_ value: String) -> String {
        let parts = value.split(separator: "-")
        guard parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]) else { return value }
        let weekday = PerspectiveDate.heading(for: value).components(separatedBy: "·").last?.trimmingCharacters(in: .whitespaces) ?? ""
        return "\(parts[0])年\(month)月\(day)日" + weekday
    }
}

extension View {
    func readerCard(_ padding: CGFloat = 16) -> some View {
        frame(maxWidth: .infinity, alignment: .leading).surfaceCard(padding: padding)
    }

    func readerButton(filled: Bool = false, height: CGFloat = 40) -> some View {
        font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 12).frame(minHeight: height)
            .foregroundStyle(filled ? .white : ReaderTheme.pine)
            .background(filled ? ReaderTheme.pine : ReaderTheme.surface, in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(filled ? .clear : ReaderTheme.pine.opacity(0.26)) }
    }
}

struct ReaderTools: View {
    @Environment(ReaderClient.self) private var client
    let context: ReaderContext

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Button { client.assistant = context } label: {
                HStack(spacing: 7) {
                    Text("✦").font(.system(size: 19))
                    Text("AI 助手")
                }.frame(width: 102, height: 44).background(ReaderTheme.assistant, in: .rect(cornerRadius: 12))
            }
            Button { client.lookup = LookupRequest(text: "", context: context.text) } label: {
                Text("查词翻译").frame(width: 88, height: 44).background(ReaderTheme.pine, in: .rect(cornerRadius: 8))
            }
        }.font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
            .buttonStyle(ScrollTapButtonStyle()).shadow(color: .black.opacity(0.15), radius: 7, y: 4)
            .padding(.trailing, 10).padding(.bottom, 12)
    }
}
