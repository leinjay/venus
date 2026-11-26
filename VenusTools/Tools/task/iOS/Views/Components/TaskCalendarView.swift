import SwiftUI

struct TaskCalendarView: View {
    @Binding var selection: Date
    let database: TaskDatabase
    let now: Date
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @State private var month = Date()
    @State private var dayStatuses: [Date: [TaskCalendarDayStatus: Int]] = [:]

    private var monthInterval: DateInterval? { calendar.dateInterval(of: .month, for: month) }
    private var monthStart: Date { monthInterval?.start ?? month }
    private struct StatusRequest: Equatable {
        let month: DateInterval?
        let revision: Int
        let now: Date
        let calendar: Calendar
    }

    private var statusRequest: StatusRequest {
        StatusRequest(month: monthInterval, revision: database.revision, now: now, calendar: calendar)
    }
    private var weekdays: [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let offset = calendar.firstWeekday - 1
        return Array(symbols[offset...] + symbols[..<offset])
    }
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(monthStart.formatted(.dateTime.year().month(.wide).locale(locale)))
                    .font(.footnote.weight(.semibold))
                Spacer()
                Button { changeMonth(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .accessibilityLabel("上个月")
                Button { changeMonth(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .accessibilityLabel("下个月")
            }
            TaskMonthGrid(calendar: calendar, monthStart: monthStart, weekdays: weekdays,
                          columnSpacing: 0, rowSpacing: 2) { weekday in
                Text(weekday).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 24)
            } dayCell: { day in
                dayCell(day)
            }
            ViewThatFits(in: .horizontal) {
                legend(TaskCalendarDayStatus.allCases)
                VStack(spacing: 4) {
                    legend([.completed, .pending])
                    legend([.overdue, .rescheduled])
                }
            }
        }
        .onAppear { month = selection }
        .onChange(of: selection) { _, date in month = date }
        .task(id: statusRequest) {
            let request = statusRequest
            guard let interval = request.month else {
                dayStatuses = [:]
                return
            }
            let tasks = database.tasks
            let history = database.executionHistory
            let calculation = Task.detached(priority: .utility) {
                TaskExecutionHistory.calendarStatuses(tasks: tasks, history: history, in: interval,
                                                      now: request.now, calendar: request.calendar)
            }
            let statuses = await withTaskCancellationHandler { await calculation.value } onCancel: { calculation.cancel() }
            guard !Task.isCancelled else { return }
            dayStatuses = statuses
        }
    }

    private func dayCell(_ day: Date) -> some View {
        let selected = calendar.isDate(day, inSameDayAs: selection)
        let counts = dayStatuses[calendar.startOfDay(for: day), default: [:]]
        let statuses = TaskCalendarDayStatus.allCases.filter { counts[$0, default: 0] > 0 }
        let value = statuses.map { "\($0.rawValue) \(counts[$0, default: 0]) 次" }.joined(separator: "，")
        return Button { selection = day } label: {
            VStack(spacing: 2) {
                Text("\(calendar.component(.day, from: day))")
                    .font(.footnote.weight(selected ? .semibold : .regular))
                    .frame(width: 30, height: 30)
                    .foregroundStyle(selected ? Color.white : AppTheme.ink)
                    .background(selected ? AppTheme.pine : .clear, in: Circle())
                HStack(spacing: 1) {
                    ForEach(statuses, id: \.self) { status in marker(status) }
                }
                .frame(height: 9)
                .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
        .accessibilityValue(value.isEmpty ? "当天无执行计划或记录" : value)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func legend(_ statuses: [TaskCalendarDayStatus]) -> some View {
        HStack(spacing: 10) {
            ForEach(statuses, id: \.self) { status in
                HStack(spacing: 3) {
                    marker(status).accessibilityHidden(true)
                    Text(status.rawValue).font(.caption2).foregroundStyle(AppTheme.secondary)
                }.fixedSize()
            }
        }
    }

    private func marker(_ status: TaskCalendarDayStatus) -> some View {
        Image(systemName: status.symbol)
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(status.tint)
            .frame(width: 8, height: 9)
    }

    private func changeMonth(_ offset: Int) {
        if let date = calendar.date(byAdding: .month, value: offset, to: monthStart) { month = date }
    }
}

struct TaskMonthGrid<WeekdayLabel: View, DayCell: View>: View {
    let calendar: Calendar
    let monthStart: Date?
    let weekdays: [String]
    let columnSpacing: CGFloat
    let rowSpacing: CGFloat
    @ViewBuilder let weekdayLabel: (String) -> WeekdayLabel
    @ViewBuilder let dayCell: (Date) -> DayCell

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: columnSpacing), count: 7), spacing: rowSpacing) {
            ForEach(Array(weekdays.enumerated()), id: \.offset) { _, weekday in
                weekdayLabel(weekday)
            }
            if let monthStart {
                let leadingDays = (calendar.component(.weekday, from: monthStart) - calendar.firstWeekday + 7) % 7
                let count = calendar.range(of: .day, in: .month, for: monthStart)?.count ?? 0
                let days = (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: monthStart) }
                ForEach(0..<leadingDays, id: \.self) { _ in Color.clear.frame(height: 44) }
                ForEach(days, id: \.self, content: dayCell)
            }
        }
    }
}

extension TaskCalendarDayStatus {
    var symbol: String {
        switch self {
        case .completed: return "checkmark.circle.fill"
        case .pending: return "circle"
        case .overdue: return "exclamationmark.circle.fill"
        case .rescheduled: return "arrow.clockwise"
        }
    }

    var tint: Color {
        switch self {
        case .completed: return .green
        case .pending: return AppTheme.amber
        case .overdue: return .red
        case .rescheduled: return AppTheme.secondary
        }
    }
}
