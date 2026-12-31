import SwiftUI
import MacHealthGuardianCore

struct ReplayProcesses: View {
    let event: MonitorEvent
    let detail: EventProcesses?
    let pending: Bool
    let enabled: Bool
    @Binding var selected: Resource
    let compact: Bool
    let snapshots: [ReplaySnapshot]
    @Binding var expanded: Bool
    @Binding var comparing: Bool
    @State private var span: ProcessComparison.Span?
    @State private var falling = false
    @Environment(\.colorScheme) private var scheme

    private var canCompare: Bool { snapshots.count > 1 && enabled }
    private var comparison: ProcessComparison { ProcessComparison(frames: snapshots, resource: selected) }
    private var showingChanges: Bool { comparing && canCompare }

    var body: some View {
        let data = comparison
        let pair =
            showingChanges
            ? span.flatMap({ data.spans.contains($0) ? $0 : nil }) ?? data.preferred(for: event.id) : nil
        let differences = pair.map { data.rows(for: $0, falling: falling) } ?? []
        let count = showingChanges ? differences.count : detail?[selected].count ?? 0
        VStack(alignment: .leading, spacing: compact ? 2 : 3) {
            HStack(spacing: 7) {
                Text(showingChanges ? "进程对比" : "进程快照").font(.system(size: 15, weight: .semibold)).fixedSize()
                if let detail, !showingChanges {
                    Text(detail.sampledAt.timeText).font(.caption.monospacedDigit()).foregroundStyle(
                        .secondary)
                }
                if canCompare {
                    Button {
                        comparing.toggle()
                        expanded = false
                        span = nil
                        falling = false
                    } label: {
                        Label(
                            showingChanges ? "看排行" : "前后变化",
                            systemImage: showingChanges ? "list.number" : "arrow.left.arrow.right"
                        )
                        .font(.callout.weight(.medium)).foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7).frame(height: 26).background(
                            Color.accentColor.opacity(0.09), in: Capsule())
                    }.touch(radius: 13).help("对比这次卡顿不同时刻的进程采样")
                }
                if count > 5 || expanded {
                    expandButton(count: count)
                }
                Spacer(minLength: 0)
                if detail != nil || showingChanges {
                    Segments(entries: [Resource.cpu, .memory, .read, .write], selected: $selected) {
                        $0.rawValue
                    }.frame(width: 190)
                }
            }
            if showingChanges {
                changes(data, pair: pair, rows: differences)
            } else if let detail {
                let rows = detail[selected]
                if rows.isEmpty {
                    message("本次采样没有可显示的" + selected.rawValue + "占用。")
                } else {
                    ForEach(Array(rows.prefix(expanded ? rows.count : 5).enumerated()), id: \.offset) {
                        i, entry in
                        if i > 0 { Divider() }
                        rank(i, entry, top: rows[0].value)
                    }
                    footer(hint, count: rows.count)
                }
            } else if pending && enabled {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在采集附近的进程…")
                }
            } else if enabled, let name = event.process {
                InfoRow("旧记录仅保留 CPU 首位", name)
            } else {
                message(enabled ? "这条记录没有当时的进程快照，无法事后补录。" : "已关闭进程明细。可在「数据管理」中开启。")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onValueChange(of: selected) { _ in expanded = false }
        .onValueChange(of: event.id) { _ in
            span = nil
            expanded = false
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).padding(.vertical, 5)
    }

    private var hint: String {
        switch selected {
        case .cpu: "单核满载为 100%，条形按整机 \(Machine.processors) 个逻辑核心折算。"
        case .memory, .growth: "条形按本机 \(Machine.physicalMemory.gbText) 内存折算。"
        case .read, .write: "按磁盘" + selected.rawValue + "速度排序，最长条代表第一名。"
        }
    }
    private func footer(_ text: String, count: Int) -> some View {
        HStack(spacing: 7) {
            Label(text, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if expanded && count > 5 { expandButton(count: count) }
        }
    }

    private func expandButton(count: Int) -> some View {
        Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 3) {
                Text(expanded ? "收起" : "展开全部 \(count) 项")
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
            }.padding(.horizontal, 6).frame(height: 25)
                .font(.callout.weight(.medium)).foregroundStyle(Color.accentColor)
        }.touch(radius: 8).fixedSize()
    }

    private func rank(_ index: Int, _ entry: EventProcesses.Entry, top: Double) -> some View {
        let (meter, capacity): (Meter, Double) =
            switch selected {
            case .cpu: (.cpu, Double(Machine.processors) * 100)
            case .memory, .growth: (.memory, Machine.physicalMemory * 1073741824)
            case .read: (.read, top)
            case .write: (.write, top)
            }
        let fraction = min(1, max(0, entry.value / max(1, capacity)))
        return HStack(spacing: 9) {
            Text("\(index+1)").foregroundStyle(.secondary).font(.caption).frame(width: 16)
            Image(systemName: entry.name.first?.isLowercase == true ? "terminal" : "app")
                .font(.system(size: 12, weight: .medium)).frame(width: 21, height: 21)
                .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 6) {
                Text(entry.name).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                if let origin = entry.origin {
                    Text(origin).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(
                        .middle
                    )
                    .padding(.horizontal, 6).padding(.vertical, 2).background(
                        .secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
                }
            }.frame(minWidth: 176, maxWidth: .infinity, alignment: .leading)
                .help(description(entry) + (entry.origin == nil ? "" : "（根据应用或工作目录推断）"))
            GeometryReader { geo in
                Capsule().fill(.secondary.opacity(0.12)).overlay(alignment: .leading) {
                    Capsule().fill(meter.replayColor(scheme)).frame(width: geo.size.width * fraction)
                }
            }.frame(maxWidth: .infinity).frame(height: 6)
            HStack(spacing: 6) {
                if selected == .cpu {
                    Text(String(format: "≈ %.1f 核", entry.value / 100)).font(.caption).foregroundStyle(
                        .secondary)
                }
                Text(amount(entry.value)).fontWeight(.semibold).frame(minWidth: 62, alignment: .trailing)
            }.monospacedDigit().frame(width: selected == .cpu ? 133 : 102, alignment: .trailing).lineLimit(1)
                .minimumScaleFactor(0.84)
        }.frame(height: compact ? 22 : 24)
    }

    @ViewBuilder private func changes(
        _ data: ProcessComparison, pair: ProcessComparison.Span?, rows: [ProcessComparison.Row]
    ) -> some View {
        let choices = data.spans
        if let pair {
            HStack {
                if choices.count > 1 {
                    Picker(
                        "比较时段",
                        selection: Binding(
                            get: { pair },
                            set: {
                                span = $0
                                expanded = false
                            })
                    ) {
                        ForEach(choices, id: \.self) { Text(data.label($0)).tag($0) }
                    }.labelsHidden().controlSize(.small).frame(width: 145)
                } else {
                    Text(data.label(pair)).font(.callout.weight(.medium))
                }
                if let leader = rows.first, let delta = leader.delta, (falling ? delta < 0 : delta > 0) {
                    Text(
                        (falling ? "下降最多  " : "增长最多  ") + description(leader.entry) + "  " + difference(delta)
                            + (selected == .cpu ? " 个百分点" : "")
                    )
                    .font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(tone(delta))
                    .help(description(leader.entry))
                }
                Spacer(minLength: 0)
                Button {
                    falling.toggle()
                } label: {
                    Label(falling ? "降幅优先" : "增幅优先", systemImage: "arrow.up.arrow.down").font(.caption)
                        .foregroundStyle(Color.accentColor).padding(.horizontal, 5).frame(height: 24)
                }.touch().fixedSize()
            }
            if rows.isEmpty {
                message(
                    snapshots.contains(where: {
                        $0.detail?[selected].first?.token == nil && $0.detail?[selected].isEmpty == false
                    }) ? "旧快照没有进程标识，仅支持查看当时的排行。" : "这两个时刻没有可对比的进程读数。")
            } else {
                HStack(spacing: 7) {
                    Text("进程 / 归属").frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(snapshots) { frame in
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(frame.label)
                            Text(frame.detail?.sampledAt.timeText ?? "无快照").monospacedDigit()
                        }.frame(width: 85, alignment: .trailing)
                            .foregroundStyle(frame.id == event.id ? Color.accentColor : Color.secondary)
                    }
                    Text(selected == .cpu ? "变化（百分点）" : "变化").frame(width: 99, alignment: .trailing)
                }.font(.caption).foregroundStyle(.secondary)
                ForEach(rows.prefix(expanded ? rows.count : 5)) { item in
                    Divider()
                    HStack(spacing: 7) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.entry.name)
                            if let source = item.entry.origin {
                                Text(source).font(.caption).foregroundStyle(.secondary)
                            }
                        }.lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                            .help(description(item.entry))
                        ForEach(snapshots.indices, id: \.self) { i in
                            Text(item.values[i].map(amount) ?? "—").frame(width: 85, alignment: .trailing)
                                .foregroundStyle(
                                    i == pair.from || i == pair.to ? Color.primary : Color.secondary)
                        }
                        Text(item.delta.map(difference) ?? "—")
                            .foregroundStyle(tone(item.delta)).fontWeight(.semibold)
                            .frame(width: 99, alignment: .trailing)
                    }.monospacedDigit().font(.callout).lineLimit(1).minimumScaleFactor(0.80)
                }
                footer("仅比较同一进程。未入榜或缺少读数以 — 表示。", count: rows.count)
            }
        } else {
            message(pending ? "正在等待进程采样…" : "需要两份不同时间的进程快照才能比较。")
        }
    }

    private func tone(_ delta: Double?) -> Color {
        guard let delta, delta != 0 else { return .secondary }
        if scheme == .dark { return delta > 0 ? .orange : .green }
        return delta > 0
            ? Color(red: 0.71, green: 0.28, blue: 0.03) : Color(red: 0.03, green: 0.43, blue: 0.32)
    }

    private func description(_ entry: EventProcesses.Entry) -> String {
        entry.name + (entry.origin.map { " · " + $0 } ?? "")
    }

    private func amount(_ value: Double) -> String {
        switch selected {
        case .cpu: String(format: "%.1f%%", value)
        case .memory, .growth: formatBytes(value)
        case .read, .write: value.bytesPerSecondText
        }
    }
    private func difference(_ delta: Double) -> String {
        let sign = delta < 0 ? "−" : delta > 0 ? "+" : ""
        if selected == .cpu {
            return sign + (abs(delta) > 0 && abs(delta) < 0.05 ? "<0.1" : String(format: "%.1f", abs(delta)))
        }
        return sign + amount(abs(delta))
    }
}
