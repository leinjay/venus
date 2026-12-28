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
        draft.task.source = "会议录音"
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
                    let color = link.branchIndex.map(MeetingMapTree.color(for:)) ?? AppTheme.secondary
                    context.stroke(path, with: .color(color.opacity(link.secondary ? 0.45 : 0.63)), style: style)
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
