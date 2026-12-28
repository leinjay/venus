import SwiftUI

enum AppTab: String, CaseIterable, Identifiable {
    case tasks = "庶务", recordings = "拾音", assistant = "AI 助手", perspective = "视角", atlas = "四隅"

    var id: Self { self }
    var symbol: String {
        switch self {
        case .tasks: "bell"
        case .recordings: "waveform"
        case .assistant: "sparkles"
        case .perspective: "book.closed"
        case .atlas: "map"
        }
    }

    var label: some View { Label(rawValue, systemImage: symbol) }
}

struct TabHeader<Actions: View>: View {
    let tab: AppTab
    var title: String? = nil
    var leadingAction: (() -> Void)? = nil
    @ViewBuilder var actions: () -> Actions
    @EnvironmentObject private var navigation: AppNavigation
    @EnvironmentObject private var remote: RemoteAccount

    var body: some View {
        HStack(spacing: 6) {
            if let leadingAction {
                Button(action: leadingAction) { TabActionIcon(symbol: "line.3.horizontal") }
                    .accessibilityLabel("历史对话")
                    .padding(.trailing, 4)
            }
            Text(title ?? tab.rawValue)
                .font(title == nil ? .title.bold() : .headline)
                .foregroundStyle(AppTheme.ink)
                .lineLimit(1).minimumScaleFactor(0.75)
                .layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            actions()
            Button {
                navigation.settings = .home
            } label: {
                Group {
                    if let reader = remote.reader {
                        ReaderAvatar(client: reader, size: 38)
                    } else {
                        Image(systemName: "person.fill")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(AppTheme.pine)
                            .frame(width: 38, height: 38)
                            .background(AppTheme.sage, in: Circle())
                    }
                }
                .overlay { Circle().strokeBorder(AppTheme.pine.opacity(0.14)) }
                .frame(width: 44, height: 44)
                .contentShape(Circle())
            }
            .accessibilityLabel("账户与设置")
            .accessibilityIdentifier("account.settings")
        }
        .buttonStyle(.plain)
        .foregroundStyle(AppTheme.pine)
        .padding(.leading, 20).padding(.trailing, 17)
        .padding(.vertical, 6)
        .frame(maxWidth: 780)
        .frame(maxWidth: .infinity)
        .background(AppTheme.canvas.ignoresSafeArea(edges: .top))
    }
}

struct TabActionIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .frame(width: 38, height: 38)
            .background(AppTheme.surface, in: Circle())
            .overlay { Circle().strokeBorder(AppTheme.line) }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }
}
