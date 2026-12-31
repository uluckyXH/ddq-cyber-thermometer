import SwiftUI
import MacHealthGuardianCore

struct ReplayDetail: View {
    @ObservedObject var model: MonitorModel
    let episode: ReplayEpisode
    let event: MonitorEvent
    @Binding var replay: ReplaySelection
    let height: CGFloat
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
                ReplayChart(
                    model: model, event: event, episode: episode, replay: $replay, tick: model.point.time,
                    height: min(192, max(70, height - (compact ? 419 : 472))))
            }.padding(compact ? 10 : 13).surface(radius: 16)
            ReplayProcesses(
                event: event, detail: detail, pending: pending, enabled: model.preferences.names,
                selected: $replay.ranking, compact: compact)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: String {
        let value = event.reading(selectedMeter)
        let label = selectedMeter == .pressure ? "内存压力估值" : selectedMeter.title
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
        let name = top.name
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

private struct ReplayProcesses: View {
    let event: MonitorEvent
    let detail: EventProcesses?
    let pending: Bool
    let enabled: Bool
    @Binding var selected: Resource
    let compact: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 3 : 6) {
            HStack(spacing: 8) {
                Text("进程快照").font(.system(size: 15, weight: .semibold))
                if let detail {
                    Text(detail.sampledAt.timeText).font(.caption.monospacedDigit()).foregroundStyle(
                        .secondary)
                    Spacer()
                    Segments(entries: [Resource.cpu, .memory, .read, .write], selected: $selected) {
                        $0.rawValue
                    }.frame(width: 205)
                }
            }
            if let detail {
                let rows = detail[selected]
                if rows.isEmpty {
                    Text("本次采样没有可显示的" + selected.rawValue + "占用。").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { i, entry in
                    if i > 0 { Divider() }
                    row(i, entry, top: rows.first?.value ?? 0)
                }
                Label(hint, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
            } else if pending && enabled {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在采集附近的进程…")
                }
            } else if enabled, let name = event.process {
                InfoRow("旧记录仅保留 CPU 首位", name)
            } else {
                Text(enabled ? "这条记录没有当时的进程快照，无法事后补录。" : "已关闭进程明细。可在「数据管理」中开启。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var hint: String {
        switch selected {
        case .cpu: "单核满载为 100%，条形按整机 \(Machine.processors) 个逻辑核心折算。"
        case .memory, .growth: "按进程内存占用排序，条形按本机 \(Machine.physicalMemory.gbText) 内存折算。"
        case .read, .write: "按当时的磁盘" + selected.rawValue + "速度排序，最长条代表第一名。"
        }
    }

    private func row(_ index: Int, _ entry: EventProcesses.Entry, top: Double) -> some View {
        let value = entry.value
        let (meter, capacity, amount): (Meter, Double, String) =
            switch selected {
            case .cpu: (.cpu, Double(Machine.processors) * 100, String(format: "%.1f%%", value))
            case .memory, .growth: (.memory, Machine.physicalMemory * 1073741824, formatBytes(value))
            case .read: (.read, top, value.bytesPerSecondText)
            case .write: (.write, top, value.bytesPerSecondText)
            }
        let tint = meter.replayColor(scheme)
        return HStack(spacing: 10) {
            Text("\(index+1)").foregroundStyle(.secondary).font(.caption).frame(width: 14)
            Image(
                systemName: entry.name.hasSuffix("d") || entry.name.first?.isLowercase == true
                    ? "terminal" : "app"
            )
            .font(.system(size: 13, weight: .medium)).frame(width: 22, height: 22)
            .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            Text(entry.name).lineLimit(1).truncationMode(.middle).help(entry.name)
                .frame(maxWidth: .infinity, alignment: .leading)
            GeometryReader { geo in
                Capsule().fill(.secondary.opacity(0.12)).overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(
                        width: geo.size.width * min(1, max(0, value / max(1, capacity))))
                }
            }.frame(maxWidth: .infinity).frame(height: 6)
            HStack(spacing: 6) {
                if selected == .cpu {
                    Text(String(format: "≈ %.1f 核", value / 100)).font(.caption).foregroundStyle(.secondary)
                }
                Text(amount).fontWeight(.semibold).frame(minWidth: 63, alignment: .trailing)
            }.monospacedDigit().frame(width: 135, alignment: .trailing).lineLimit(1).minimumScaleFactor(0.84)
        }.frame(height: compact ? 24 : 27)
    }
}
