import SwiftUI

struct TaskTimelineView: View {
    let slots: [TaskTimelineSlot]
    let now: Date
    let title: String
    var range: Binding<TaskTimelineRange>? = nil
    var isLoading = false
    var onEnterFullScreen: () -> Void = {}
    let onOpen: (UUID) -> Void

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .footnote) private var timeWidth: CGFloat = 48

    private let branchWidth: CGFloat = 28
    private let branchInset: CGFloat = 10
    private let nodeY: CGFloat = 24
    private var timeColumnWidth: CGFloat { dynamicTypeSize.isAccessibilitySize ? 0 : timeWidth }

    var body: some View {
        let hasSlots = !isLoading && !slots.isEmpty
        VenusCanvas(title: title, embeddedHeight: hasSlots ? 360 : 68,
                    canZoom: hasSlots, onEnterFullScreen: onEnterFullScreen) {
            if let range {
                TaskTimelineRangeControl(range: range, now: now)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
        } content: { canvas in
            if isLoading {
                ProgressView()
                    .frame(width: canvas.size.width, height: canvas.size.height)
                    .accessibilityLabel("正在整理时间线")
            } else if slots.isEmpty {
                Text("此时段没有匹配任务")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .frame(width: canvas.size.width, height: canvas.size.height)
            } else {
                track(width: max(1, canvas.size.width - 16), canvas: canvas)
                    .padding(8 * canvas.scale)
            }
        }
    }

    private func track(width: CGFloat, canvas: VenusCanvasContext) -> some View {
        let scale = canvas.scale
        return LazyVStack(alignment: .leading, spacing: 13 * scale) {
            ForEach(slots) { slot in
                slotContent(slot) { id in canvas.openOutsideCanvas { onOpen(id) } }
                    .venusCanvasScale(scale, width: width)
            }
        }
        .background(alignment: .leading) {
            Capsule()
                .fill(AppTheme.pine.opacity(0.29))
                .frame(width: 1.5 * scale)
                .padding(.leading, (timeColumnWidth + branchInset - 0.75) * scale)
                .padding(.top, nodeY * scale)
                .padding(.bottom, 6 * scale)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func slotContent(_ slot: TaskTimelineSlot, onSelect: @escaping (UUID) -> Void) -> some View {
        switch slot.id {
        case .day(let date): dayMarker(date)
        case .allDay: taskGroup(slot.results, time: "全天", onSelect: onSelect)
        case .time(let date): taskGroup(slot.results, time: timeLabel(date), onSelect: onSelect)
        case .now: nowMarker
        }
    }

    private func timeLabel(_ date: Date) -> String {
        date.formatted(Date.VerbatimFormatStyle(
            format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            locale: locale, timeZone: calendar.timeZone, calendar: calendar
        ))
    }

    private func timeColumn(_ time: String?, highlighted: Bool = false) -> some View {
        Group {
            if let time, timeColumnWidth > 0 {
                Text(time)
                    .font(.footnote.monospacedDigit().weight(.semibold))
                    .foregroundStyle(highlighted ? AppTheme.pineDark : AppTheme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            } else {
                Color.clear
            }
        }
        .frame(width: timeColumnWidth, height: nodeY * 2, alignment: .trailing)
        .accessibilityHidden(true)
    }

    private func branch(tint: Color, isCurrent: Bool = false) -> some View {
        let diameter: CGFloat = isCurrent ? 14 : 11
        return ZStack(alignment: .leading) {
            Rectangle()
                .fill(tint.opacity(0.47))
                .frame(width: branchWidth - branchInset, height: 1)
                .offset(x: branchInset)
            Circle()
                .fill(AppTheme.surface)
                .overlay { Circle().strokeBorder(tint.opacity(0.8), lineWidth: 1) }
                .overlay { Circle().fill(tint).frame(width: isCurrent ? 7 : 4, height: isCurrent ? 7 : 4) }
                .frame(width: diameter, height: diameter)
                .offset(x: branchInset - diameter / 2)
        }
        .frame(width: branchWidth, height: nodeY * 2, alignment: .leading)
        .accessibilityHidden(true)
    }

    private func taskGroup(_ results: [TaskExecutionResult], time: String, onSelect: @escaping (UUID) -> Void) -> some View {
        VStack(spacing: 7) {
            ForEach(results) { result in
                HStack(alignment: .top, spacing: 0) {
                    timeColumn(result.id == results.first?.id ? time : nil)
                    branch(tint: TaskCalendarDayStatus(result.entry.status).tint)
                    TaskTimelineCard(result: result, time: time) { onSelect(result.task.id) }
                }
            }
        }
    }

    private func dayMarker(_ day: Date) -> some View {
        let format = Date.FormatStyle(locale: Locale(identifier: "zh_CN"), calendar: calendar, timeZone: calendar.timeZone)
            .month().day().weekday(.abbreviated)
        return HStack(spacing: 0) {
            timeColumn(nil)
            branch(tint: AppTheme.pine.opacity(0.7))
            Text(day.formatted(format))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.pineDark)
            Rectangle()
                .fill(AppTheme.pine.opacity(0.20))
                .frame(height: 1)
                .padding(.leading, 8)
        }
        .accessibilityAddTraits(.isHeader)
    }

    private var nowMarker: some View {
        let time = timeLabel(now)
        return HStack(spacing: 0) {
            timeColumn(time, highlighted: true)
            branch(tint: AppTheme.pine, isCurrent: true)
            Text(dynamicTypeSize.isAccessibilitySize ? "现在 · \(time)" : "现在")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.surface)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(AppTheme.pine, in: Capsule())
            Rectangle()
                .fill(AppTheme.pine.opacity(0.29))
                .frame(height: 1)
                .padding(.leading, 8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("现在 \(time)")
    }
}

private struct TaskTimelineCard: View {
    let result: TaskExecutionResult
    let time: String
    let onOpen: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var status: TaskCalendarDayStatus { TaskCalendarDayStatus(result.entry.status) }

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: .top, spacing: 9) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        if let number = result.task.displayID { TaskNumberLabel(number: number).fixedSize() }
                        TaskSourceLabel(source: result.task.source)
                    }
                    if dynamicTypeSize.isAccessibilitySize {
                        Text(time).font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(AppTheme.secondary)
                    }
                    Text(result.task.title)
                        .font(.headline)
                        .foregroundStyle(AppTheme.ink)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    if !result.task.summary.isEmpty {
                        Text(result.task.summary)
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    }
                    badges
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AppTheme.pine.opacity(0.62))
                    .padding(.top, 4)
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(AppTheme.line) }
            .shadow(color: AppTheme.pineDark.opacity(0.08), radius: 5, x: 0, y: 3)
            .contentShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(time)
    }

    @ViewBuilder private var badges: some View {
        if result.task.priority == .high {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { statusBadge; priorityLabel }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 5) { statusBadge; priorityLabel }
            }
        } else {
            statusBadge
        }
    }

    private var statusBadge: some View {
        Label {
            Text(result.entry.status.title).foregroundStyle(AppTheme.ink)
        } icon: {
            Image(systemName: status.symbol).foregroundStyle(status.tint)
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(status.tint.opacity(0.12), in: Capsule())
    }

    private var priorityLabel: some View {
        Label("高优先级", systemImage: "flag.fill")
            .font(.caption2.weight(.medium))
            .foregroundStyle(AppTheme.pineDark)
    }
}

private struct TaskTimelineRangeControl: View {
    @Binding var range: TaskTimelineRange
    let now: Date

    @Environment(\.calendar) private var calendar
    @State private var editing = false

    var body: some View {
        let interval = range.interval(now: now, calendar: calendar)
        let start = interval?.start ?? now
        Button { editing = true } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Label("起点", systemImage: "calendar.badge.clock")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.secondary)
                    Text(rangeDateLabel(start, now: now, calendar: calendar))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.ink)
                    if let end = interval?.end {
                        Text("至 \(rangeDateLabel(end, now: now, calendar: calendar))")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                    }
                }
                Spacer(minLength: 0)
                Label("\(range.days) 天", systemImage: "slider.horizontal.3")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.pineDark)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(AppTheme.sage, in: Capsule())
                    .fixedSize()
            }
            .multilineTextAlignment(.leading)
            .padding(12)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(AppTheme.line) }
            .contentShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint("调整时间线起点和跨度")
        .sheet(isPresented: $editing) {
            TaskTimelineRangeEditor(range: range, start: start, now: now) { range = $0 }
        }
    }
}

private struct TaskTimelineRangeEditor: View {
    let now: Date
    let apply: (TaskTimelineRange) -> Void

    @Environment(\.calendar) private var calendar
    @Environment(\.dismiss) private var dismiss
    @State private var start: Date
    @State private var days: Int
    @State private var followsDefaultStart: Bool

    init(range: TaskTimelineRange, start: Date, now: Date, apply: @escaping (TaskTimelineRange) -> Void) {
        self.now = now
        self.apply = apply
        _start = State(initialValue: start)
        _days = State(initialValue: range.days)
        _followsDefaultStart = State(initialValue: range.customStart == nil)
    }

    var body: some View {
        let range = TaskTimelineRange(customStart: followsDefaultStart ? nil : start, days: days)
        let interval = range.interval(now: now, calendar: calendar)
        NavigationStack {
            Form {
                Section {
                    DatePicker("起点", selection: Binding(get: { start }, set: { date in
                        start = date
                        followsDefaultStart = false
                    }), displayedComponents: [.date, .hourAndMinute])
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                }
                Section {
                    Stepper(value: $days, in: TaskTimelineRange.allowedDays) {
                        LabeledContent("跨度", value: "\(days) 天")
                    }
                    Menu("常用跨度") {
                        ForEach([1, 3, 7, 14, 30], id: \.self) { span in
                            Button("\(span) 天") { days = span }
                        }
                    }
                    if let end = interval?.end {
                        LabeledContent("结束", value: rangeDateLabel(end, now: now, calendar: calendar))
                    }
                }
                Section {
                    Button("恢复默认范围") {
                        let defaults = TaskTimelineRange()
                        start = defaults.interval(now: now, calendar: calendar)?.start ?? now
                        days = defaults.days
                        followsDefaultStart = true
                    }
                }
            }
            .navigationTitle("时间线范围")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") { apply(range); dismiss() }.disabled(interval == nil)
                }
            }
        }
    }
}

private func rangeDateLabel(_ date: Date, now: Date, calendar: Calendar) -> String {
    let format = Date.FormatStyle(locale: Locale(identifier: "zh_CN"), calendar: calendar, timeZone: calendar.timeZone)
        .month().day().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
    return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? format : format.year())
}
