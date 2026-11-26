import SwiftUI

struct TaskDependencyView: View {
    let tasks: [ReminderItem]
    let current: UUID
    var onOpen: (UUID) -> Void

    var body: some View {
        let layout = TaskDependencyLayout(tasks: tasks, current: current)
        VenusCanvas(title: "任务依赖图", embeddedHeight: 290) {
            VStack(alignment: .leading, spacing: 2) {
                Text("前置 → 后续").font(.subheadline.weight(.semibold))
                Text("\(layout.tasks.count) 项任务").font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        } content: { canvas in
            TaskDependencyDiagram(layout: layout, current: current) { id in
                canvas.openOutsideCanvas { onOpen(id) }
            }
            .venusCanvasScale(canvas.scale)
        }
    }
}

private struct TaskDependencyLayout {
    let tasks: [ReminderItem]
    let frames: [UUID: CGRect]
    let size: CGSize
    let connectors: [TaskDependencyConnector]

    init(tasks: [ReminderItem], current: UUID) {
        let related = TaskRules.dependencyIDs(for: current, tasks: tasks)
        let nodes = TaskRules.latestTasks(tasks).filter { related.contains($0.id) }.sorted { $0.id.uuidString < $1.id.uuidString }
        let depths = TaskRules.dependencyDepths(nodes)
        let groups = Dictionary(grouping: nodes) { depths[$0.id] ?? 0 }
        let columns = 1 + (depths.values.max() ?? 0)
        let rows = max(1, groups.values.map(\.count).max() ?? 0)
        let nodeSize = CGSize(width: 184, height: 96)
        let columnStep: CGFloat = 260
        let rowStep: CGFloat = 132
        let margin: CGFloat = 16
        self.tasks = nodes
        size = CGSize(width: margin * 2 + nodeSize.width + CGFloat(columns - 1) * columnStep,
                      height: margin * 2 + nodeSize.height + CGFloat(rows - 1) * rowStep)
        var frames: [UUID: CGRect] = [:]
        for (column, group) in groups {
            for (row, task) in group.enumerated() {
                let origin = CGPoint(x: margin + CGFloat(column) * columnStep, y: margin + CGFloat(row) * rowStep)
                frames[task.id] = CGRect(origin: origin, size: nodeSize)
            }
        }
        self.frames = frames
        connectors = nodes.flatMap { dependent in
            dependent.prerequisiteIDs.compactMap { prerequisiteID in
                guard prerequisiteID != dependent.id, let start = frames[prerequisiteID], let end = frames[dependent.id] else { return nil }
                let startColumn = depths[prerequisiteID, default: 0]
                let endColumn = depths[dependent.id, default: 0]
                let skipsColumn = abs(endColumn - startColumn) > 1
                let detourY = start.maxY + min(margin - 4, (rowStep - nodeSize.height) / 2)
                let detour = skipsColumn ? (y: detourY, columnGap: columnStep - nodeSize.width) : nil
                return TaskDependencyConnector(from: start, to: end, detour: detour)
            }
        }
    }
}

private struct TaskDependencyDiagram: View {
    let layout: TaskDependencyLayout
    let current: UUID
    var onOpen: (UUID) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for connector in layout.connectors {
                    let line = Path { path in
                        path.move(to: connector.start)
                        if let detour = connector.detour {
                            path.addCurve(to: detour.exit, control1: connector.startControl,
                                          control2: CGPoint(x: connector.startControl.x, y: detour.exit.y))
                            path.addLine(to: detour.entry)
                        }
                        let entryControl = connector.detour.map { CGPoint(x: connector.endControl.x, y: $0.entry.y) }
                        path.addCurve(to: connector.end, control1: entryControl ?? connector.startControl, control2: connector.endControl)
                    }
                    context.stroke(line, with: .color(AppTheme.pine.opacity(0.65)), lineWidth: 2)
                    if let (left, right) = connector.arrowBase {
                        let arrow = Path {
                            $0.move(to: connector.end)
                            $0.addLine(to: left)
                            $0.addLine(to: right)
                            $0.closeSubpath()
                        }
                        context.fill(arrow, with: .color(AppTheme.pine))
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            ForEach(layout.tasks) { task in
                if let frame = layout.frames[task.id] {
                    Button { onOpen(task.id) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                                if task.id == current { Text("当前任务").font(.caption2).bold() }
                            }
                            Text(task.title).font(.subheadline).lineLimit(2).multilineTextAlignment(.leading)
                            Text(task.isDone ? "已完成" : "待完成").font(.caption2)
                        }
                        .padding(12)
                        .frame(width: frame.width, height: frame.height, alignment: .leading)
                        .background(task.id == current ? AppTheme.sage : AppTheme.surface, in: RoundedRectangle(cornerRadius: 15))
                        .overlay {
                            RoundedRectangle(cornerRadius: 15).strokeBorder(task.id == current ? AppTheme.pine : AppTheme.line,
                                                                           lineWidth: task.id == current ? 2 : 1)
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 15))
                    }
                    .buttonStyle(.plain)
                    .position(x: frame.midX, y: frame.midY)
                }
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
    }
}
