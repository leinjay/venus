import SwiftUI

struct TaskCard: View {
    let task: ReminderItem
    let blocked: Int
    let now: Date
    let execution: TaskExecutionEntry?
    @Binding var revealedTaskID: UUID?
    let onOpen: () -> Void
    let onToggle: () -> Void
    let onDelete: () -> Void
    @State private var dragOffset: CGFloat = 0

    private var isRevealed: Bool { revealedTaskID == task.id }
    private let actionWidth: CGFloat = 76
    private var revealWidth: CGFloat { actionWidth * 2 }
    private var toggleTitle: String { task.isDone ? "标为未完成" : "标为已完成" }

    private func reveal(_ id: UUID?) {
        withAnimation(.easeOut(duration: 0.2)) { revealedTaskID = id }
    }

    private func tapCard() {
        if revealedTaskID != nil { reveal(nil) } else { onOpen() }
    }

    private func finishSwipe(_ translation: CGFloat?) {
        withAnimation(.easeOut(duration: 0.2)) {
            if let translation {
                if translation <= -24 { revealedTaskID = task.id }
                if translation >= 24, isRevealed { revealedTaskID = nil }
            }
            dragOffset = 0
        }
    }

    private func actionButton(_ title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button {
            reveal(nil)
            action()
        } label: {
            Text(title).font(.caption.weight(.semibold)).multilineTextAlignment(.center)
                .padding(.horizontal, 4)
                .frame(width: actionWidth).frame(maxHeight: .infinity)
                .foregroundStyle(.white).background(color)
        }.buttonStyle(.plain)
    }

    var body: some View {
        let offset = min(0, max(-revealWidth, (isRevealed ? -revealWidth : 0) + dragOffset))
        TaskCardContent(task: task, blocked: blocked, now: now, execution: execution)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { tapCard() }
        .accessibilityAction(named: Text(toggleTitle)) { reveal(nil); onToggle() }
        .accessibilityAction(named: Text("删除")) { reveal(nil); onDelete() }
        .offset(x: offset)
        .background(alignment: .trailing) {
            HStack(spacing: 0) {
                actionButton(toggleTitle, color: AppTheme.pine, action: onToggle)
                actionButton("删除", color: .red, action: onDelete)
            }
            .opacity(offset < 0 ? 1 : 0)
            .allowsHitTesting(isRevealed)
            .accessibilityHidden(!isRevealed)
        }
        .overlay {
            SwipeRowTouchSurface(
                isRevealed: isRevealed,
                onTap: tapCard,
                onSwipeChanged: { dragOffset = $0 },
                onSwipeFinished: finishSwipe
            )
            .padding(.trailing, -offset)
            .accessibilityHidden(true)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onDisappear {
            if isRevealed { revealedTaskID = nil }
        }
    }
}

private struct TaskCardContent: View {
    let task: ReminderItem
    let blocked: Int
    let now: Date
    let execution: TaskExecutionEntry?

    private var isOverdue: Bool { TaskRules.isOverdue(task, now: now) }
    private var statusTitle: String { task.isDone ? "已完成" : "未完成" }

    private var executionDate: Date? {
        if task.schedule.recurrence == .once { return task.completedAt ?? task.schedule.trigger() }
        guard !task.isDone else { return nil }
        return task.schedule.nextOccurrence(after: now)
    }

    private func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 HH:mm"
        return formatter.string(from: date)
    }

    private var executionTimeText: String {
        if let execution {
            return execution.scheduleMode == .day ? "全天" : formattedDate(execution.scheduledAt)
        }
        return executionDate.map(formattedDate) ?? (task.isDone ? "已完成" : "未安排时间")
    }

    private var executionTimeTitle: String {
        if let execution { return "当日计划 · \(execution.status.title)" }
        return task.schedule.recurrence == .once ? "上次执行时间" : "下次执行时间"
    }

    private func timeInfo(_ label: String, value: String, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 3) {
            Text(label)
            Text(value).lineLimit(1).minimumScaleFactor(0.75)
        }.accessibilityElement(children: .combine)
    }

    private struct Badge {
        let title: String
        var color = AppTheme.pine
        var icon: String? = nil
        var spokenTitle: String? = nil
    }

    private var badgeLine: some View {
        let recurrence = task.schedule.recurrenceLabel
        var statuses: [Badge] = []
        if isOverdue { statuses.append(Badge(title: "逾期", color: .red)) }
        statuses.append(Badge(title: task.schedule.recurrence == .once ? "单次" : recurrence, spokenTitle: recurrence))
        statuses.append(Badge(title: statusTitle, color: task.isDone ? AppTheme.pine : AppTheme.amber))
        if task.priority != .unspecified {
            statuses.append(Badge(title: task.priority.title, color: task.priority == .high ? AppTheme.terracotta : AppTheme.pine))
        }
        if blocked > 0 {
            statuses.insert(Badge(title: "\(blocked)", color: AppTheme.amber, icon: "link",
                                  spokenTitle: "\(blocked) 个前置任务未完成"), at: 1)
        }
        let badges = statuses + task.tags.map { Badge(title: "\($0.key):\($0.value)") }

        return ViewThatFits(in: .horizontal) {
            badgeStrip(badges, showing: badges.count)
            badgeStrip(badges, showing: statuses.count)
            badgeStrip(badges, showing: 2)
            HStack(spacing: 4) {
                TaskSourceLabel(source: task.source)
                if let first = badges.first { badgeView(first).fixedSize() }
                badgeView(Badge(title: "+\(badges.count - 1)")).fixedSize()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((["来源：\(task.source)"] + badges.map { $0.spokenTitle ?? $0.title }).joined(separator: "，"))
    }

    private func badgeStrip(_ badges: [Badge], showing count: Int) -> some View {
        HStack(spacing: 4) {
            TaskSourceLabel(source: task.source)
            ForEach(Array(badges.prefix(count).enumerated()), id: \.offset) { _, badge in
                badgeView(badge)
            }
            if badges.count > count {
                badgeView(Badge(title: "+\(badges.count - count)", color: AppTheme.pine))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func badgeView(_ badge: Badge) -> some View {
        HStack(spacing: 3) {
            if let icon = badge.icon { Image(systemName: icon) }
            Text(badge.title)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(badge.color)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(badge.color.opacity(0.10), in: Capsule())
    }

    private var titleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let number = task.displayID {
                TaskNumberLabel(number: number).fixedSize()
            }
            if task.isDone {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(AppTheme.pine).accessibilityHidden(true)
            }
            Text(task.title).foregroundStyle(AppTheme.ink)
                .strikethrough(task.isDone).lineLimit(1)
        }.font(.headline)
    }

    var body: some View {
        let summary = task.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 9) {
            TaskCardHeaderLayout {
                titleRow
                badgeLine
                if !summary.isEmpty {
                    Text(summary)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.ink.opacity(0.78))
                        .lineSpacing(2)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
            }
            Rectangle()
                .fill(AppTheme.line)
                .frame(height: 1)
                .accessibilityHidden(true)
            HStack(alignment: .bottom, spacing: 8) {
                timeInfo(executionTimeTitle, value: executionTimeText, alignment: .leading)
                Spacer(minLength: 0)
                timeInfo("创建时间", value: formattedDate(task.addedAt), alignment: .trailing)
            }
            .font(.caption2)
            .foregroundStyle(AppTheme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(padding: 16)
        .contentShape(Rectangle())
    }
}

private struct TaskCardHeaderLayout: Layout {
    private let columnGap: CGFloat = 8
    private let rowGap: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ??
            (subviews[0].sizeThatFits(.unspecified).width + columnGap + subviews[1].sizeThatFits(.unspecified).width)
        return CGSize(width: width, height: arrange(subviews, width: width))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = arrange(subviews, width: bounds.width, at: bounds.origin)
    }

    private func arrange(_ subviews: Subviews, width: CGFloat, at origin: CGPoint? = nil) -> CGFloat {
        let title = subviews[0]
        let badges = subviews[1]
        let summary = subviews.count > 2 ? subviews[2] : nil
        let titleIdeal = title.sizeThatFits(.unspecified)
        let badgesIdeal = badges.sizeThatFits(.unspecified)

        func place(_ view: LayoutSubview, x: CGFloat = 0, y: CGFloat = 0, width: CGFloat) {
            guard let origin else { return }
            view.place(at: CGPoint(x: origin.x + x, y: origin.y + y), anchor: .topLeading,
                       proposal: ProposedViewSize(width: width, height: nil))
        }

        if titleIdeal.width + columnGap + badgesIdeal.width <= width {
            let rowHeight = max(titleIdeal.height, badgesIdeal.height)
            place(title, y: (rowHeight - titleIdeal.height) / 2, width: titleIdeal.width)
            place(badges, x: width - badgesIdeal.width, y: (rowHeight - badgesIdeal.height) / 2, width: badgesIdeal.width)
            guard let summary else { return rowHeight }
            let summaryTop = rowHeight + rowGap
            place(summary, y: summaryTop, width: width)
            return summaryTop + summary.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }

        let titleHeight = title.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        place(title, width: width)
        var badgeTop = titleHeight + rowGap
        if let summary {
            place(summary, y: badgeTop, width: width)
            badgeTop += summary.sizeThatFits(ProposedViewSize(width: width, height: nil)).height + rowGap
        }
        place(badges, y: badgeTop, width: width)
        return badgeTop + badges.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
    }
}

struct TaskSourceLabel: View {
    let source: String

    var body: some View {
        Text("来源：\(source)")
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(AppTheme.pineDark)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(AppTheme.pine.opacity(0.10), in: Capsule())
    }
}

struct TaskNumberLabel: View {
    let number: Int
    var accessibilityTitle = "任务编号"

    var body: some View {
        Text(verbatim: "#\(number)")
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(AppTheme.pineDark)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(AppTheme.pine.opacity(0.10), in: Capsule())
            .accessibilityLabel("\(accessibilityTitle) \(number)")
    }
}
