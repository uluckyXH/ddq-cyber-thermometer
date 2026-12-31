import SwiftUI
import MacHealthGuardianCore

struct TimelinePage: View {
    @ObservedObject var model: MonitorModel
    @State private var replay = ReplaySelection()

    private struct ListKey: Equatable {
        let first: UUID?
        let last: UUID?
        let count: Int
        init(_ events: [MonitorEvent]) {
            first = events.first?.id
            last = events.last?.id
            count = events.count
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let issue = model.archive.problem {
                Text(issue).foregroundStyle(.orange).font(.callout).padding(.vertical, 4)
            }
            if !model.preferences.events {
                HStack {
                    Text("已关闭事件记录，仅展示已有记录。")
                    Button("数据管理") { model.selectScreen(.storage) }
                }.font(.callout).padding(.vertical, 5)
            }
            if let episode = replay.current,
                let event = model.archive.events.first(where: { $0.id == replay.selected })
            {
                GeometryReader { bounds in
                    HStack(spacing: 0) {
                        records(selected: episode.id)
                            .frame(width: min(224, max(184, bounds.size.width * 0.23)))
                        Divider()
                        ScrollViewReader { scroll in
                            ScrollView {
                                ReplayDetail(
                                    model: model, episode: episode, event: event,
                                    replay: $replay, height: bounds.size.height
                                )
                                .id(episode.id)
                                .padding(.horizontal, bounds.size.width < 860 ? 14 : 22)
                                .padding(.vertical, bounds.size.height < 540 ? 10 : 15)
                                .id("replayTop")
                            }
                            .onValueChange(of: episode.id) { _ in scroll.scrollTo("replayTop", anchor: .top) }
                        }
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath").font(.largeTitle).foregroundStyle(.secondary)
                    Text("暂无卡顿记录").font(.headline)
                    Text(
                        model.preferences.events
                            ? "遇到卡顿时，点「刚才卡了」标记当前时刻。持续高负载与热警告也会自动记录。" : "在数据管理中开启事件记录后即可回看。"
                    )
                    .foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { replay.reload(model.archive.events) }
        .onReceive(model.replayMoves) { replay.move($0) }
        .onValueChange(of: ListKey(model.archive.events)) { _ in
            let target = model.archive.events.first.flatMap { event in
                event.reason == "刚才卡了" && !replay.episodes.contains(where: { $0.contains(event.id) })
                    ? event.id : nil
            }
            replay.reload(model.archive.events, focus: target)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 11) {
            Button {
                model.selectScreen(model.beforeReplay)
            } label: {
                Label("返回", systemImage: "chevron.left").font(.callout)
            }.touch(glass: true, radius: 15).keyboardShortcut("[", modifiers: .command)
                .help("返回" + model.beforeReplay.title)
            Image(nsImage: MenuPanel.logo).resizable().frame(width: 26, height: 26)
            Text("卡顿回看").font(.system(size: 17, weight: .semibold))
            Spacer()
            Button {
                model.action?(.overview)
            } label: {
                Label("简约总览", systemImage: "rectangle.split.2x2").font(.callout)
            }.touch(glass: true, radius: 15).keyboardShortcut("1", modifiers: .command)
            Button {
                model.action?(.pin)
            } label: {
                Image(systemName: "pin")
            }
            .touch(glass: true, radius: 15).help("固定实时小窗")
            Button {
                model.bookmark()
            } label: {
                Label("刚才卡了", systemImage: "bookmark").font(.callout.weight(.semibold))
                    .padding(.horizontal, 13).frame(height: 30).foregroundStyle(.white)
                    .background(Color.accentColor, in: Capsule())
            }.touch(radius: 15).disabled(!model.preferences.events)
        }.padding(.leading, 90).padding(.trailing, 18).frame(height: 54)
    }

    private func records(selected: UUID) -> some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(replay.episodes.enumerated()), id: \.element.id) { i, row in
                            if i == 0
                                || !Calendar.current.isDate(
                                    row.first.time, inSameDayAs: replay.episodes[i - 1].first.time)
                            {
                                Text(day(row.first.time)).font(.callout.weight(.medium)).foregroundStyle(
                                    .secondary
                                )
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 3)
                            }
                            Button {
                                replay.choose(row)
                            } label: {
                                ReplayRow(row: row, active: row.id == selected).equatable()
                            }.touch(radius: 12).id(row.id)
                                .accessibilityAddTraits(row.id == selected ? .isSelected : [])
                        }
                    }.padding(.horizontal, 9).padding(.top, 3).padding(.bottom, 8)
                }.onValueChange(of: selected) { id in scroll.scrollTo(id) }
            }
            HStack(spacing: 3) {
                Button {
                    replay.move(-1)
                } label: {
                    Image(systemName: "arrow.up.square").font(.system(size: 14)).frame(width: 24, height: 26)
                }.touch(radius: 6).help("上一条记录（↑）").accessibilityLabel("上一条记录")
                    .disabled(selected == replay.episodes.first?.id)
                Button {
                    replay.move(1)
                } label: {
                    Image(systemName: "arrow.down.square").font(.system(size: 14)).frame(
                        width: 24, height: 26)
                }.touch(radius: 6).help("下一条记录（↓）").accessibilityLabel("下一条记录")
                    .disabled(selected == replay.episodes.last?.id)
                Text("切换记录")
                Spacer()
                Text("\(replay.episodes.count) 次")
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 11).frame(height: 33).padding(
                .bottom, 4)
        }
        .background(.primary.opacity(0.03))
    }

    private func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "今天" }
        if Calendar.current.isDateInYesterday(date) { return "昨天" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}

private struct ReplayRow: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.active == rhs.active
    }
    let row: ReplayEpisode
    let active: Bool
    @Environment(\.colorScheme) private var scheme
    private var icon: String {
        switch row.first.kind {
        case .mark: "bookmark"
        case .recovery: "checkmark.circle"
        case .other: "exclamationmark.triangle"
        default: row.first.suggested.symbol
        }
    }
    var body: some View {
        let color = row.first.kind == .mark ? Color.accentColor : row.first.suggested.replayColor(scheme)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium))
                .accessibilityHidden(true)
                .foregroundStyle(active ? Color.white : color)
                .frame(width: 29, height: 29).background(
                    active ? Color.accentColor : color.opacity(0.11), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Text(row.first.kind == .load ? "CPU 高负载" : row.title).fontWeight(.semibold).lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    if row.first.kind != .mark, row.preferred.kind == .mark {
                        Image(systemName: "bookmark.fill").font(.caption2).foregroundStyle(Color.accentColor)
                    }
                }.foregroundStyle(active ? Color.accentColor : Color.primary)
                let stamp = row.first.time
                let subtitle =
                    row.end.map {
                        String(stamp.timeText.prefix(5)) + " · "
                            + duration($0.timeIntervalSince(stamp)).replacingOccurrences(of: " ", with: "")
                    } ?? stamp.timeText
                Text(subtitle).font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.85)
                    .foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 9).frame(height: 59)
            .background(active ? Color.accentColor.opacity(0.14) : .clear, in: shape)
            .overlay(shape.strokeBorder(Color.accentColor.opacity(active ? 0.32 : 0), lineWidth: 0.8))
            .contentShape(shape)
            .help(row.first.time.fullTimeText + " · " + row.first.reason)
    }
}

extension Meter {
    func replayColor(_ scheme: ColorScheme) -> Color {
        switch self {
        case .pressure, .memory, .swap: .blue
        case .write: .purple
        default: overviewTint(scheme)
        }
    }
}
