import SwiftUI

struct RecordingMeetingView: View {
    @ObservedObject var tasks: TaskStore
    let item: VoiceRecording
    let transcriptionAvailable: Bool
    var onPlay: (TimeInterval) -> Void

    @EnvironmentObject private var navigation: AppNavigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var extraction: MeetingExtraction?
    @State private var sourceDigest: String?
    @State private var request: Task<Void, Never>?
    @State private var generationID = UUID()
    @State private var suggestionToAdd: MeetingExtraction.Suggestion?
    @State private var error: String?

    private var matchesTranscript: Bool {
        guard let extraction else { return false }
        return extraction.sourceDigest == sourceDigest
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let extraction {
                    mindMapSection(extraction)
                    tasksSection(extraction)
                } else {
                    introduction
                }
                controls
            }
            .padding(16)
        }
        .onAppear {
            updateSource()
            do { extraction = try MeetingExtraction.load(for: item.id) }
            catch { self.error = "会议成果读取失败，原文件已保留。" }
        }
        .onChange(of: item.transcriptLines.last?.id) { _, _ in updateSource() }
        .onChange(of: item.transcriptForAnalysis) { _, _ in updateSource() }
        .onChange(of: transcriptionAvailable) { _, ready in if !ready { cancel() } }
        .onDisappear { cancel() }
        .navigationDestination(item: $suggestionToAdd) { suggestion in
            TaskEditorView(store: tasks, newDraft: draft(for: suggestion),
                           onSaved: { _ in suggestionToAdd = nil },
                           onClose: { suggestionToAdd = nil })
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.title2.weight(.semibold))
                .foregroundStyle(AppTheme.pine)
                .frame(width: 49, height: 49)
                .background(AppTheme.sage, in: RoundedRectangle(cornerRadius: 15))
                .accessibilityHidden(true)
            Text("把讨论整理成思维导图")
                .font(.title2.weight(.semibold))
                .foregroundStyle(AppTheme.ink)
                .accessibilityAddTraits(.isHeader)
            Text("找到主要议题、结论和待办，点开要点可回听原录音。")
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background {
            RoundedRectangle(cornerRadius: 24)
                .fill(LinearGradient(colors: [AppTheme.sage, AppTheme.surface],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 24).strokeBorder(AppTheme.line, lineWidth: 1)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            ConversationModelControl(purpose: .dialogue).disabled(request != nil)
            if let extraction {
                RecordingCacheStamp(date: extraction.savedAt, previousTranscript: !matchesTranscript)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(AppTheme.terracotta).textSelection(.enabled)
            }
            if request != nil {
                HStack(spacing: 10) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
                        .accessibilityHidden(true)
                    Text("正在整理议题和行动项").font(.subheadline.weight(.medium))
                    Spacer()
                    Button("停止", action: cancel).font(.caption.weight(.semibold))
                }
                ProgressView().progressViewStyle(.linear)
            } else {
                Button(action: generate) {
                    Label(extraction == nil ? "生成会议成果" : "重新生成",
                          systemImage: extraction == nil ? "sparkles" : "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(AppTheme.pine)
            }
        }
        .surfaceCard(padding: 15)
    }

    private func mindMapSection(_ current: MeetingExtraction) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("思维导图", icon: "point.3.connected.trianglepath.dotted")
            if current.steps.isEmpty {
                Text("当前成果里没有可展示的会议要点。")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
            } else {
                MeetingMindMap(title: current.topic ?? item.title, steps: current.steps,
                               edges: current.edges, onPlay: onPlay)
                    .id(current.savedAt)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(padding: 14)
    }

    private func tasksSection(_ current: MeetingExtraction) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("建议任务", icon: "checklist")
            if current.suggestions.isEmpty {
                Text("这段会议内容里没有明确的行动项。").font(.subheadline).foregroundStyle(AppTheme.secondary)
            }
            ForEach(current.suggestions) { suggestion in
                VStack(alignment: .leading, spacing: 8) {
                    Text(suggestion.title).font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                    if let detail = suggestion.detail, !detail.isEmpty {
                        Text(detail).font(.subheadline).foregroundStyle(AppTheme.secondary)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { suggestionMetadata(suggestion) }
                        VStack(alignment: .leading, spacing: 5) { suggestionMetadata(suggestion) }
                    }
                    .font(.caption)
                    .foregroundStyle(AppTheme.pine)

                    HStack {
                        if let time = suggestion.atSeconds {
                            Button { onPlay(time) } label: {
                                Label(playerTimeText(time), systemImage: "play.circle").font(.caption.monospacedDigit())
                            }
                            .accessibilityLabel("播放任务来源 \(playerTimeText(time))")
                        }
                        Spacer()
                        if tasks.item(suggestion.id) != nil {
                            Button("查看任务") { navigation.openTask(suggestion.id) }.buttonStyle(.bordered)
                        } else if tasks.deleted.contains(where: { $0.id == suggestion.id }) {
                            Text("已移至任务回收站").font(.caption).foregroundStyle(AppTheme.secondary)
                        } else if matchesTranscript, transcriptionAvailable {
                            Button("添加任务") { suggestionToAdd = suggestion }.buttonStyle(.borderedProminent)
                        }
                    }
                    .controlSize(.small)
                    .tint(AppTheme.pine)
                }
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppTheme.canvas, in: RoundedRectangle(cornerRadius: 15))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(padding: 14)
    }

    private func sectionTitle(_ title: String, icon: String) -> some View {
        Label {
            Text(title).font(.headline).foregroundStyle(AppTheme.ink)
        } icon: {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.pine)
                .frame(width: 30, height: 30)
                .background(AppTheme.sage, in: RoundedRectangle(cornerRadius: 9))
        }
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func suggestionMetadata(_ suggestion: MeetingExtraction.Suggestion) -> some View {
        if let assignee = suggestion.assignee, !assignee.isEmpty {
            Label(assignee, systemImage: "person")
        }
        if let due = suggestion.due, !due.isEmpty {
            Label(due, systemImage: "calendar")
        }
    }

    private func generate() {
        guard request == nil, transcriptionAvailable else { return }
        let id = UUID()
        generationID = id
        error = nil
        request = Task {
            defer { if generationID == id { request = nil } }
            do {
                let result = try await MeetingExtraction.generate(for: item, replacing: extraction)
                guard generationID == id, !Task.isCancelled else { return }
                try result.save(for: item.id)
                extraction = result
            } catch is CancellationError {
                if generationID == id { self.error = "已停止生成。" }
            } catch {
                if generationID == id { self.error = error.localizedDescription }
            }
        }
    }

    private func updateSource() {
        cancel()
        sourceDigest = MeetingExtraction.digest(item.analysisContext)
    }

    private func cancel() {
        generationID = UUID()
        request?.cancel()
        request = nil
    }

    private func draft(for suggestion: MeetingExtraction.Suggestion) -> TaskDraft {
        var draft = TaskDraft()
        draft.task.id = suggestion.id
        draft.meetingSuggestionID = suggestion.id
        draft.task.title = suggestion.title
        var notes = [suggestion.detail ?? ""]
        if let assignee = suggestion.assignee, !assignee.isEmpty { notes.append("负责人：\(assignee)") }
        if let due = suggestion.due, !due.isEmpty { notes.append("会议提及的期限：\(due)") }
        let sourceTime = suggestion.atSeconds.map { " · " + playerTimeText($0) } ?? ""
        notes.append("来源：\(item.title)\(sourceTime)")
        draft.task.body = notes.filter { !$0.isEmpty }.joined(separator: "\n")
        draft.input = String("\(suggestion.title)\n\(draft.task.body)".prefix(2_000))
        return draft
    }
}

private struct MeetingMapTree {
    struct Branch: Identifiable {
        let step: MeetingExtraction.Step
        let children: [Branch]
        var id: String { step.id }
    }

    enum NodeID: Hashable {
        case root
        case topic(String)
    }

    struct Link {
        let from: NodeID
        let to: NodeID
        let color: Color
        var secondary = false
    }

    let branches: [Branch]
    let leafCount: Int
    let links: [Link]
    let steps: [String: MeetingExtraction.Step]
    let relationships: [MeetingExtraction.Edge]

    init(steps: [MeetingExtraction.Step], edges: [MeetingExtraction.Edge]) {
        var order: [String: Int] = [:]
        let topics = steps.filter { step in
            guard order[step.id] == nil else { return false }
            order[step.id] = order.count
            return true
        }
        self.steps = Dictionary(uniqueKeysWithValues: topics.map { ($0.id, $0) })
        let relationships = edges.filter { edge in
            guard let from = order[edge.from], let to = order[edge.to] else { return false }
            return from < to
        }
        self.relationships = relationships

        var parents: [String: String] = [:]
        for edge in relationships where parents[edge.to] == nil { parents[edge.to] = edge.from }
        leafCount = topics.count - Set(parents.values).count
        let byParent = Dictionary(grouping: topics, by: { parents[$0.id] })
        var links: [Link] = []

        func makeBranch(_ topic: MeetingExtraction.Step, color: Color, parent: NodeID) -> Branch {
            let node = NodeID.topic(topic.id)
            links.append(Link(from: parent, to: node, color: color))
            return Branch(step: topic, children: (byParent[topic.id] ?? []).map {
                makeBranch($0, color: color, parent: node)
            })
        }

        branches = (byParent[nil] ?? []).enumerated().map { index, topic in
            makeBranch(topic, color: Self.color(for: index), parent: .root)
        }
        let secondaryLinks = relationships.filter { parents[$0.to] != $0.from }.map {
            Link(from: .topic($0.from), to: .topic($0.to), color: AppTheme.secondary, secondary: true)
        }
        self.links = secondaryLinks + links
    }

    static func color(for index: Int) -> Color {
        let colors = [AppTheme.pine, Color(hex: 0x206381), Color(hex: 0x8B4B2C), Color(hex: 0x6C5487)]
        return colors[index % colors.count]
    }
}

private struct MeetingMapAnchors: PreferenceKey {
    static var defaultValue: [MeetingMapTree.NodeID: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [MeetingMapTree.NodeID: Anchor<CGRect>],
                       nextValue: () -> [MeetingMapTree.NodeID: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct MeetingMindMap: View {
    let title: String
    let tree: MeetingMapTree
    var onPlay: (TimeInterval) -> Void

    init(title: String, steps: [MeetingExtraction.Step], edges: [MeetingExtraction.Edge],
         onPlay: @escaping (TimeInterval) -> Void) {
        self.title = title
        self.tree = MeetingMapTree(steps: steps, edges: edges)
        self.onPlay = onPlay
    }

    var body: some View {
        VenusCanvas(title: "会议思维导图", embeddedHeight: 320, centersContent: true) {
            EmptyView()
        } content: { canvas in
            MeetingMapContent(title: title, tree: tree, canvas: canvas, onPlay: onPlay)
                .venusCanvasScale(canvas.scale)
        }
    }
}

private struct MeetingMapContent: View {
    let title: String
    let tree: MeetingMapTree
    let canvas: VenusCanvasContext
    var onPlay: (TimeInterval) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var nodeWidth = 136.0
    @State private var selection: MeetingMapTree.Branch?
    @State private var timeToPlay: TimeInterval?

    private let horizontalInset: CGFloat = 12

    private var availableNodeWidth: CGFloat {
        canvas.size.width > horizontalInset * 2 ? canvas.size.width - horizontalInset * 2 : nodeWidth * 1.55
    }

    private var fittedNodeWidth: CGFloat {
        let preferred = min(nodeWidth, availableNodeWidth)
        guard tree.leafCount > 0, !dynamicTypeSize.isAccessibilitySize else { return preferred }
        let spacing = CGFloat(tree.leafCount - 1) * MeetingMapBranchView.horizontalSpacing
        let fitted = ((availableNodeWidth - spacing) / CGFloat(tree.leafCount)).rounded(.down)
        return fitted >= nodeWidth * 0.67 ? min(fitted, preferred) : preferred
    }

    var body: some View {
        VStack(spacing: 34) {
            hub
                .anchorPreference(key: MeetingMapAnchors.self, value: .bounds) { [.root: $0] }
            HStack(alignment: .top, spacing: MeetingMapBranchView.horizontalSpacing) {
                ForEach(Array(tree.branches.enumerated()), id: \.element.id) { index, branch in
                    MeetingMapBranchView(branch: branch, color: MeetingMapTree.color(for: index),
                                         width: fittedNodeWidth) { selection = $0 }
                }
            }
        }
        .padding(.vertical, 18)
        .padding(.horizontal, horizontalInset)
        .backgroundPreferenceValue(MeetingMapAnchors.self) { anchors in
            connectors(anchors)
        }
        .sheet(item: $selection, onDismiss: playSelectedTime) { branch in
            topicDetail(branch.step)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private func playSelectedTime() {
        guard let timeToPlay else { return }
        self.timeToPlay = nil
        canvas.openOutsideCanvas { onPlay(timeToPlay) }
    }

    private var hub: some View {
        HStack(alignment: .center, spacing: 9) {
            Image(systemName: "sparkle")
                .font(.subheadline.weight(.semibold))
                .frame(width: 30, height: 30)
                .background(.white.opacity(0.17), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .frame(minWidth: min(nodeWidth, availableNodeWidth), maxWidth: min(nodeWidth * 1.55, availableNodeWidth))
        .background {
            RoundedRectangle(cornerRadius: 15)
                .fill(LinearGradient(colors: [AppTheme.pine, AppTheme.pineDark],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .shadow(color: AppTheme.pine.opacity(0.18), radius: 8, x: 0, y: 4)
        .accessibilityAddTraits(.isHeader)
    }

    private func connectors(_ anchors: [MeetingMapTree.NodeID: Anchor<CGRect>]) -> some View {
        GeometryReader { geometry in
            Canvas { context, _ in
                for link in tree.links {
                    guard let source = anchors[link.from], let target = anchors[link.to] else { continue }
                    let from = geometry[source], to = geometry[target]
                    let start = CGPoint(x: from.midX, y: from.maxY)
                    let end = CGPoint(x: to.midX, y: to.minY)
                    let middle = (start.y + end.y) / 2
                    let path = Path { path in
                        path.move(to: start)
                        path.addCurve(to: end, control1: CGPoint(x: start.x, y: middle),
                                      control2: CGPoint(x: end.x, y: middle))
                    }
                    let style = StrokeStyle(lineWidth: link.secondary ? 1.2 : 2, lineCap: .round,
                                            dash: link.secondary ? [3, 4] : [])
                    context.stroke(path, with: .color(link.color.opacity(link.secondary ? 0.45 : 0.63)), style: style)
                }
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func topicDetail(_ step: MeetingExtraction.Step) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(step.title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(AppTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                if let detail = step.detail, !detail.isEmpty {
                    Text(detail).foregroundStyle(AppTheme.ink).textSelection(.enabled)
                }
                ForEach(tree.relationships.indices, id: \.self) { index in
                    let edge = tree.relationships[index]
                    if edge.to == step.id, let label = edge.label, !label.isEmpty,
                       let parent = tree.steps[edge.from] {
                        Label {
                            Text("\(parent.title) · \(label)")
                        } icon: {
                            Image(systemName: "link")
                        }
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                    }
                }
                if let time = step.atSeconds {
                    Button {
                        timeToPlay = time
                        selection = nil
                    } label: {
                        Label("回听原录音  \(playerTimeText(time))", systemImage: "play.circle.fill")
                            .monospacedDigit()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.pine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .background(AppTheme.surface.ignoresSafeArea())
    }
}

private struct MeetingMapBranchView: View {
    static let horizontalSpacing: CGFloat = 12

    let branch: MeetingMapTree.Branch
    let color: Color
    let width: CGFloat
    var onSelect: (MeetingMapTree.Branch) -> Void

    var body: some View {
        VStack(spacing: 28) {
            Button { onSelect(branch) } label: {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 5) {
                        Circle().fill(color).frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                        Spacer(minLength: 2)
                        if let time = branch.step.atSeconds {
                            Label(playerTimeText(time), systemImage: "play.circle")
                                .font(.caption2.monospacedDigit())
                        } else {
                            Image(systemName: "ellipsis")
                                .font(.caption2.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                    }
                    .foregroundStyle(color)
                    Text(branch.step.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.ink)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(width: width, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(AppTheme.surface)
                        .overlay { RoundedRectangle(cornerRadius: 12).fill(color.opacity(0.055)) }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(color.opacity(0.35), lineWidth: 1)
                }
                .shadow(color: color.opacity(0.1), radius: 3, x: 0, y: 2)
            }
            .buttonStyle(.plain)
            .accessibilityHint("查看要点")
            .anchorPreference(key: MeetingMapAnchors.self, value: .bounds) { [.topic(branch.id): $0] }

            if !branch.children.isEmpty {
                HStack(alignment: .top, spacing: Self.horizontalSpacing) {
                    ForEach(branch.children) { child in
                        MeetingMapBranchView(branch: child, color: color, width: width, onSelect: onSelect)
                    }
                }
            }
        }
    }
}
