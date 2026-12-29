import SwiftUI

struct RecordingMeetingView: View {
    @ObservedObject var tasks: TaskStore
    let store: RecordingStore
    let item: VoiceRecording
    let transcriptionAvailable: Bool
    let cacheReadFailed: Bool
    @Binding var extraction: MeetingExtraction?
    var onPlay: (TimeInterval) -> Void

    @EnvironmentObject private var navigation: AppNavigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sourceDigest: String?
    @State private var request: Task<Void, Never>?
    @State private var generationID = UUID()
    @State private var suggestionToAdd: MeetingExtraction.Suggestion?
    @State private var error: String?
    @State private var showsDialogue = false
    @State private var dialogueSourceDigest: String?
    @State private var dialogue = RecordingGenerationDialogue<MeetingExtraction>()

    private var matchesTranscript: Bool {
        guard let extraction else { return false }
        return extraction.sourceDigest == sourceDigest
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                generationCard
                if let extraction {
                    mindMapSection(extraction)
                    tasksSection(extraction)
                }
            }
            .padding(16)
        }
        .onAppear(perform: updateSource)
        .onChange(of: item.transcriptLines) { _, _ in updateSource() }
        .onChange(of: item.speakerProfiles) { _, _ in updateSource() }
        .onChange(of: item.transcriptForAnalysis) { _, _ in updateSource() }
        .onChange(of: transcriptionAvailable) { _, ready in
            if !ready {
                cancel()
                showsDialogue = false
            }
        }
        .onDisappear { cancel() }
        .sheet(isPresented: $showsDialogue) { generationDrawer }
        .navigationDestination(item: $suggestionToAdd) { suggestion in
            TaskEditorView(store: tasks, newDraft: draft(for: suggestion),
                           onSaved: { _ in suggestionToAdd = nil },
                           onClose: { suggestionToAdd = nil })
        }
    }

    private var generationCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(AppTheme.pine)
                    .frame(width: 42, height: 42)
                    .background(AppTheme.sage, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("会议成果")
                        .font(.headline)
                        .foregroundStyle(AppTheme.ink)
                        .accessibilityAddTraits(.isHeader)
                    if let extraction {
                        RecordingCacheStamp(date: extraction.savedAt, previousTranscript: !matchesTranscript)
                    } else {
                        Text("从录音转写整理议题、结论和待办。")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider().overlay(AppTheme.line)
            ConversationModelControl(purpose: .dialogue, conversation: .meeting(item.id))
                .disabled(request != nil)

            let cacheError = cacheReadFailed && extraction == nil && request == nil ? "会议成果读取失败，原文件已保留。" : nil
            if let message = error ?? cacheError {
                Text(message).font(.caption).foregroundStyle(AppTheme.terracotta).textSelection(.enabled)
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
                RecordingGenerationActions {
                    Button(action: generate) {
                        Label(extraction == nil ? "生成会议成果" : "重新生成",
                              systemImage: extraction == nil ? "sparkles" : "arrow.clockwise")
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!transcriptionAvailable)
                    dialogueButton
                }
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
                let reply = try await MeetingExtraction.generate(for: item, replacing: extraction)
                guard generationID == id, !Task.isCancelled else { return }
                try save(reply.draft)
                dialogueSourceDigest = nil
            } catch is CancellationError {
                if generationID == id { self.error = "已停止生成。" }
            } catch {
                if generationID == id { self.error = error.localizedDescription }
            }
        }
    }

    private func updateSource() {
        let digest = MeetingExtraction.digest(item.analysisContext)
        guard digest != sourceDigest else { return }
        cancel()
        showsDialogue = false
        sourceDigest = digest
    }

    private func openDialogue() {
        guard transcriptionAvailable, request == nil, let sourceDigest else { return }
        if dialogueSourceDigest != sourceDigest {
            dialogue = .init()
            dialogueSourceDigest = sourceDigest
        }
        showsDialogue = true
    }

    private var dialogueButton: some View {
        Button(action: openDialogue) {
            Label("AI 对话", systemImage: "bubble.left.and.bubble.right")
                .frame(maxWidth: .infinity, minHeight: 30)
        }
        .buttonStyle(.bordered)
        .disabled(!transcriptionAvailable || request != nil)
        .accessibilityHint("打开会议成果生成对话")
    }

    private func dialogueSource() throws -> VoiceRecording {
        guard let live = store.recording(item.id), store.canUseTranscription(for: live),
              dialogueSourceDigest == MeetingExtraction.digest(live.analysisContext) else {
            throw ModelFailure("录音转写已更新，请重新打开成果对话。")
        }
        return live
    }

    private var generationDrawer: some View {
        RecordingGenerationDrawer(title: "成果对话",
                                  sourceDescription: "用当前录音的转写整理议题、结论和任务。可以先看草稿，再应用到成果页。",
                                  example: "聚焦已经确认的结论，按议题整理，并单列下一步。",
                                  applyTitle: "应用到成果",
                                  modelConversation: .meeting(item.id), dialogue: $dialogue,
                                  planningMaterial: { try dialogueSource().analysisContext },
                                  generate: { guidance, run in
                                      try await MeetingExtraction.generate(for: dialogueSource(), replacing: extraction,
                                                                           guidance: guidance, run: run)
                                  }, onApply: { draft in try save(draft) }) { draft in
            VStack(alignment: .leading, spacing: 8) {
                if let topic = draft.topic { Text(topic).font(.headline) }
                if draft.steps.isEmpty && draft.suggestions.isEmpty {
                    Text("这版没有会议要点或建议任务。").foregroundStyle(AppTheme.secondary)
                }
                if !draft.steps.isEmpty {
                    Text("会议要点").font(.subheadline.weight(.semibold))
                    ForEach(draft.steps) { step in
                        let parent = draft.edges.first { $0.to == step.id }
                            .flatMap { edge in draft.steps.first { $0.id == edge.from }?.title }
                        previewRow(step.title, detail: [parent, step.detail])
                    }
                }
                if !draft.suggestions.isEmpty {
                    Text("建议任务").font(.subheadline.weight(.semibold))
                    ForEach(draft.suggestions) { task in
                        previewRow(task.title, detail: [task.detail, task.assignee, task.due])
                    }
                }
            }
            .font(.subheadline)
            .foregroundStyle(AppTheme.ink)
        }
    }

    private func previewRow(_ title: String, detail: [String?]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).fontWeight(.medium)
            let text = detail.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            if !text.isEmpty { Text(text).font(.caption).foregroundStyle(AppTheme.secondary) }
        }
    }

    private func save(_ draft: MeetingExtraction) throws {
        guard let live = store.recording(item.id), store.canUseTranscription(for: live),
              draft.sourceDigest == MeetingExtraction.digest(live.analysisContext) else {
            throw ModelFailure("录音转写已更新，请用最新内容重新生成。")
        }
        var result = draft
        result.savedAt = .now
        try result.save(for: item.id)
        extraction = result
        error = nil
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

private extension MeetingMapTree {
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

    @State private var focused: MeetingMapTree.Branch?
    @State private var collapsed: Set<String>

    init(title: String, steps: [MeetingExtraction.Step], edges: [MeetingExtraction.Edge],
         onPlay: @escaping (TimeInterval) -> Void) {
        self.title = title
        let tree = MeetingMapTree(steps: steps, edges: edges)
        self.tree = tree
        self.onPlay = onPlay
        let parents = tree.branches.filter { !$0.children.isEmpty }.map(\.id)
        _collapsed = State(initialValue: tree.leafCount > 4 ? Set(parents) : [])
    }

    private var branches: [MeetingMapTree.Branch] { focused?.children ?? tree.branches }
    private var parents: Set<String> { Set(branches.filter { !$0.children.isEmpty }.map(\.id)) }

    var body: some View {
        VenusCanvas(title: "会议思维导图", embeddedHeight: 340, initialAnchor: .center, centeringID: collapsed) {
            HStack {
                if focused != nil {
                    Button("全部分支", systemImage: "arrow.turn.up.left") { focused = nil }
                }
                Spacer()
                if !parents.isEmpty {
                    let expand = !collapsed.isDisjoint(with: parents)
                    Button(expand ? "展开全部" : "折叠全部", systemImage: expand ? "plus.square.on.square" : "minus.square") {
                        if expand { collapsed.removeAll() } else { collapsed.formUnion(parents) }
                    }
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(AppTheme.pine)
            .padding(.horizontal, 14)
        } content: { canvas in
            MeetingMapContent(title: focused?.step.title ?? title, root: focused.map { .topic($0.id) } ?? .root,
                              branches: branches, tree: tree, canvas: canvas, collapsed: $collapsed,
                              onFocus: { branch in
                                  collapsed.remove(branch.id)
                                  focused = branch
                              }, onPlay: onPlay)
                .id(focused?.id)
        }
    }
}

private struct MeetingMapContent: View {
    let title: String
    let root: MeetingMapTree.NodeID
    let branches: [MeetingMapTree.Branch]
    let tree: MeetingMapTree
    let canvas: VenusCanvasContext
    @Binding var collapsed: Set<String>
    var onFocus: (MeetingMapTree.Branch) -> Void
    var onPlay: (TimeInterval) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var nodeWidth = 132.0
    @State private var selection: MeetingMapTree.Branch?
    @State private var timeToPlay: TimeInterval?

    private let gap: CGFloat = 32

    private var columns: (left: [MeetingMapTree.Branch], right: [MeetingMapTree.Branch]) {
        var left: [MeetingMapTree.Branch] = []
        var right: [MeetingMapTree.Branch] = []
        var leftWeight = 0
        var rightWeight = 0
        for branch in branches {
            if rightWeight <= leftWeight {
                right.append(branch)
                rightWeight += branch.leafCount
            } else {
                left.append(branch)
                leftWeight += branch.leafCount
            }
        }
        return (left, right)
    }

    var body: some View {
        let sides = columns
        let depth = branches.map { $0.depth(collapsed: collapsed) }.max() ?? 0
        let columnWidth = CGFloat(depth) * (nodeWidth + gap) - gap
        let baseWidth = nodeWidth + (sides.left.isEmpty ? 1 : 2) * (nodeWidth + gap) + 24
        let fit = dynamicTypeSize.isAccessibilitySize ? 1 : max(0.72, min(1, canvas.size.width / baseWidth))
        HStack(spacing: gap) {
            if !sides.left.isEmpty {
                column(sides.left, left: true).frame(width: columnWidth, alignment: .trailing)
            }
            hub.anchorPreference(key: MeetingMapAnchors.self, value: .bounds) { [root: $0] }
            column(sides.right, left: false).frame(width: columnWidth, alignment: .leading)
        }
        .padding(12)
        .backgroundPreferenceValue(MeetingMapAnchors.self) { anchors in connectors(anchors) }
        .venusCanvasScale(canvas.scale * fit)
        .sheet(item: $selection, onDismiss: playSelectedTime) { branch in
            topicDetail(branch)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private func column(_ branches: [MeetingMapTree.Branch], left: Bool) -> some View {
        VStack(alignment: left ? .trailing : .leading, spacing: 14) {
            ForEach(branches) { branch in
                let index = tree.links.first { $0.to == .topic(branch.id) }?.branchIndex ?? 0
                MeetingMapBranchView(branch: branch, color: MeetingMapTree.color(for: index),
                                     width: nodeWidth, gap: gap, left: left, collapsed: $collapsed) { selection = $0 }
            }
        }
    }

    private func playSelectedTime() {
        guard let timeToPlay else { return }
        self.timeToPlay = nil
        canvas.openOutsideCanvas { onPlay(timeToPlay) }
    }

    private var hub: some View {
        Text(title)
            .font(.headline)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.white)
            .padding(12)
            .frame(width: nodeWidth)
            .background(AppTheme.pine, in: RoundedRectangle(cornerRadius: 14))
            .accessibilityAddTraits(.isHeader)
    }

    private func connectors(_ anchors: [MeetingMapTree.NodeID: Anchor<CGRect>]) -> some View {
        GeometryReader { geometry in
            Canvas { context, _ in
                for link in tree.links {
                    guard let source = anchors[link.from], let target = anchors[link.to] else { continue }
                    let from = geometry[source], to = geometry[target]
                    let left = to.midX < from.midX
                    let start = CGPoint(x: left ? from.minX : from.maxX, y: from.midY)
                    let end = CGPoint(x: left ? to.maxX : to.minX, y: to.midY)
                    let middle = (start.x + end.x) / 2
                    let path = Path { path in
                        path.move(to: start)
                        path.addCurve(to: end, control1: CGPoint(x: middle, y: start.y),
                                      control2: CGPoint(x: middle, y: end.y))
                    }
                    let style = StrokeStyle(lineWidth: link.secondary ? 1.2 : 2, lineCap: .round,
                                            dash: link.secondary ? [3, 4] : [])
                    let color = link.branchIndex.map(MeetingMapTree.color(for:)) ?? AppTheme.secondary
                    context.stroke(path, with: .color(color.opacity(link.secondary ? 0.45 : 0.7)), style: style)
                }
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func topicDetail(_ branch: MeetingMapTree.Branch) -> some View {
        let step = branch.step
        return ScrollView {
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
                if !branch.children.isEmpty {
                    Button("聚焦此分支", systemImage: "scope") {
                        selection = nil
                        onFocus(branch)
                    }
                    .buttonStyle(.bordered)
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
    let branch: MeetingMapTree.Branch
    let color: Color
    let width: CGFloat
    let gap: CGFloat
    let left: Bool
    @Binding var collapsed: Set<String>
    var onSelect: (MeetingMapTree.Branch) -> Void

    private var folded: Bool { collapsed.contains(branch.id) }

    var body: some View {
        HStack(spacing: gap) {
            if left { children }
            node
            if !left { children }
        }
    }

    @ViewBuilder private var children: some View {
        if !folded && !branch.children.isEmpty {
            VStack(alignment: left ? .trailing : .leading, spacing: 12) {
                ForEach(branch.children) { child in
                    MeetingMapBranchView(branch: child, color: color, width: width, gap: gap, left: left,
                                         collapsed: $collapsed, onSelect: onSelect)
                }
            }
        }
    }

    private var node: some View {
        Button { onSelect(branch) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(branch.step.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let time = branch.step.atSeconds {
                    Label(playerTimeText(time), systemImage: "play.circle")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(color)
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .frame(width: width, alignment: .leading)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12).strokeBorder(color.opacity(0.55), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("查看要点和回听原录音")
        .anchorPreference(key: MeetingMapAnchors.self, value: .bounds) { [.topic(branch.id): $0] }
        .overlay(alignment: left ? .leading : .trailing) {
            if !branch.children.isEmpty {
                Button {
                    if folded { collapsed.remove(branch.id) } else { collapsed.insert(branch.id) }
                } label: {
                    Group {
                        if folded { Text("\(branch.children.count)") }
                        else { Image(systemName: "minus") }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(color, in: Circle())
                    .frame(width: 36, height: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: left ? -18 : 18)
                .accessibilityLabel((folded ? "展开" : "折叠") + branch.step.title)
            }
        }
    }
}
