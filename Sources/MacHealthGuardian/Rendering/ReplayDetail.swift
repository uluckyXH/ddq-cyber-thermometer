import SwiftUI
import MacHealthGuardianCore

struct ReplayDetail: View {
    @ObservedObject var model: MonitorModel
    let episode: ReplayEpisode
    let event: MonitorEvent
    @Binding var replay: ReplaySelection
    let height: CGFloat
    @State private var comparing = false
    @State private var expanded = false
    @State private var showMinutes = false
    @Environment(\.colorScheme) private var scheme

    private var compact: Bool { height < 540 }
    private var moment: ReplayMoment { ReplayMoment(event) }
    private var detail: EventProcesses? { model.preferences.names ? event.processes : nil }
    private var pending: Bool { model.pendingEvents.contains(event.id) }
    private var selectedMeter: Meter { episode.first.suggested }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 9 : 14) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Text(episode.title).font(.system(size: compact ? 18 : 21, weight: .semibold)).lineLimit(1)
                        .help(episode.first.reason)
                    if let end = episode.end {
                        Label("已恢复", systemImage: "checkmark.circle").font(.caption.weight(.medium))
                            .foregroundStyle(Color.green).padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.green.opacity(0.10), in: Capsule())
                        Spacer()
                        Label(
                            "持续 " + duration(end.timeIntervalSince(episode.first.time)), systemImage: "clock"
                        )
                        .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Text(summary).foregroundStyle(.secondary).font(.callout).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true).help(summary)
            }
            VStack(spacing: compact ? 7 : 10) {
                moments
                Divider()
                HStack(spacing: 5) {
                    ForEach([Meter.cpu, .pressure, .temperature, .write]) { meter in
                        metric(meter)
                    }
                }
                if !expanded && !comparing {
                    let extraRows = min(2, max(0, (detail?[replay.ranking].count ?? 0) - 3))
                    ReplayChart(
                        model: model, event: event, episode: episode, replay: $replay, tick: model.point.time,
                        height: min(192, max(62, height - (compact ? 417 : 464) - CGFloat(extraRows) * 18)),
                        showMinutes: $showMinutes)
                }
            }.padding(compact ? 10 : 13).surface(radius: 16)
            ReplayProcesses(
                event: event, detail: detail, pending: pending, enabled: model.preferences.names,
                selected: $replay.ranking, compact: compact,
                snapshots: model.preferences.names
                    ? ReplaySnapshot.frames(in: episode, selected: event.id, events: model.archive.events)
                    : [],
                expanded: $expanded, comparing: $comparing)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: String {
        let value = event.reading(selectedMeter)
        let label =
            selectedMeter == .pressure ? "内存压力估值" : selectedMeter == .cpu ? " CPU 占用" : selectedMeter.title
        let reading = value.map { label + " " + selectedMeter.display($0) } ?? "未记录" + label
        let resource: Resource =
            switch selectedMeter {
            case .pressure: .memory
            case .write: .write
            default: .cpu
            }
        let context =
            switch moment.kind {
            case .mark: "标记时"
            case .load, .pressure: "负载升高时"
            case .recovery: "回落时"
            case .heat: "热警告时"
            case .other: "记录时"
            }
        guard let top = detail?[resource].first else { return context + reading }
        let name = top.name + (top.origin.map { "（" + $0 + "）" } ?? "")
        let amount =
            switch resource {
            case .cpu: String(format: "约合 %.1f 个核心", top.value / 100)
            case .memory, .growth: formatBytes(top.value)
            case .write, .read: top.value.bytesPerSecondText
            }
        let metric = selectedMeter == .temperature ? "的 CPU " : ""
        return context + reading + "，" + name + " " + metric + "占用最高，" + amount + "。"
    }

    @ViewBuilder private var moments: some View {
        let rows = episode.moments
        if rows.count <= 3 {
            HStack(spacing: 6) {
                ForEach(rows) { item in
                    if item.id != rows.first?.id {
                        Rectangle().fill(.secondary.opacity(0.19)).frame(height: 1)
                    }
                    step(item)
                }
                if rows.count == 1 {
                    Spacer()
                    Text(singleHint).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }.frame(height: compact ? 28 : 32)
        } else {
            // A burst of marks should not push the detail wider than the window.
            HStack {
                Text("回看时刻").font(.callout).foregroundStyle(.secondary)
                Menu {
                    ForEach(rows) { item in
                        Button {
                            replay.step(item)
                        } label: {
                            Label(
                                item.time.timeText + " · " + item.label,
                                systemImage: event.id == item.id ? "checkmark" : symbol(item))
                        }
                    }
                } label: {
                    Text(moment.label + "  " + moment.time.timeText)
                }.frame(maxWidth: 230)
                Spacer()
                Text("共 \(rows.count) 个时刻").font(.caption).foregroundStyle(.secondary)
            }.frame(height: 32)
        }
    }

    private var singleHint: String {
        switch moment.kind {
        case .mark: "未匹配到高负载时段"
        case .recovery: "未找到对应的起点"
        case .other: ""
        default: "暂无对应的回落记录"
        }
    }
    private func symbol(_ item: ReplayMoment) -> String {
        switch item.kind {
        case .mark: "bookmark"
        case .recovery: "checkmark.circle"
        case .heat: "thermometer.medium"
        case .other: "info.circle"
        default: "arrow.up.right"
        }
    }
    private func step(_ item: ReplayMoment) -> some View {
        let active = item.id == event.id
        return Button {
            replay.step(item)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol(item)).accessibilityHidden(true).foregroundStyle(
                    active ? Color.accentColor : item.kind == .recovery ? .green : .secondary)
                Text(item.label).fontWeight(.medium).lineLimit(1)
                Text(item.time.timeText).monospacedDigit().fixedSize()
            }.font(.callout).padding(.horizontal, 8).frame(height: compact ? 27 : 31)
                .fixedSize(horizontal: item.kind != .other, vertical: true)
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .background(Color.accentColor.opacity(active ? 0.13 : 0), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.accentColor.opacity(active ? 0.26 : 0), lineWidth: 0.8))
        }.touch(radius: 16).accessibilityAddTraits(active ? .isSelected : [])
            .help(item.time.fullTimeText + " · " + item.reason)
    }

    private func metric(_ key: Meter) -> some View {
        let active = key == replay.meter
        let tint = key.replayColor(scheme)
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let reading = key.display(event.reading(key))
        let parts = reading.split(separator: " ", maxSplits: 1)
        return Button {
            replay.selectMetric(key)
        } label: {
            VStack(alignment: .leading, spacing: compact ? 3 : 5) {
                HStack(spacing: 5) {
                    Image(systemName: key.symbol).foregroundStyle(tint)
                    Text(key.title).foregroundStyle(active ? tint : Color.secondary)
                    if active { Circle().fill(tint).frame(width: 5, height: 5) }
                }.font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.85)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(String(parts.first ?? "—")).font(
                        .system(size: compact ? 19 : 23, weight: .semibold, design: .rounded))
                    if parts.count == 2 { Text(String(parts[1])).font(.callout).foregroundStyle(.secondary) }
                }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.70)
            }.padding(.horizontal, 9).frame(
                maxWidth: .infinity, minHeight: compact ? 54 : 65, alignment: .leading
            )
            .background(tint.opacity(active ? 0.10 : 0), in: shape)
            .overlay(shape.strokeBorder(tint.opacity(active ? 0.30 : 0), lineWidth: 0.8))
        }.touch(radius: 11).accessibilityAddTraits(active ? .isSelected : [])
            .help("查看" + key.title + "趋势 · " + reading)
    }
}
