import SwiftUI
import MacHealthGuardianCore

/// A single event's time range. Never query the full retention period or interpolate
/// second-by-second readings from the per-minute history.
struct ReplayRange: Equatable {
    let center: Date
    let start: Date
    let end: Date

    init(_ date: Date) {
        center = Date(timeIntervalSince1970: floor(date.timeIntervalSince1970 / 60) * 60)
        start = center.addingTimeInterval(-480)
        end = center.addingTimeInterval(480)
    }

    func points(_ reports: [Report]) -> [SamplePoint] {
        reports.compactMap { r in
            guard start...end ~= r.start, r.seconds > 0 else { return nil }
            let values: [Meter: Double?] = [
                .cpu: r.peakCPU, .temperature: r.temperature, .pressure: r.pressure,
                .gpu: r.peakGPU, .memory: r.peakMemory, .swap: r.swap,
                .write: r.diskSeconds > 0 ? r.written / r.diskSeconds : nil,
            ]
            return SamplePoint(time: r.start, uptime: 0, values: values.compactMapValues { $0 })
        }
    }
}

struct ReplayChart: View {
    let model: MonitorModel
    let event: MonitorEvent
    let episode: ReplayEpisode
    @Binding var replay: ReplaySelection
    let tick: Date
    let height: CGFloat
    @State private var seconds: [SamplePoint] = []
    @State private var minutes: [SamplePoint] = []
    @State private var eventID: UUID?
    @State private var showMinutes = false
    @State private var hovered: SamplePoint?
    @State private var failed = false
    @Environment(\.colorScheme) private var scheme

    private var meter: Meter { replay.meter }
    private var interval: ReplayRange { ReplayRange(event.time) }
    private var minuteMode: Bool { seconds.isEmpty || (showMinutes && !minutes.isEmpty) }
    private var points: [SamplePoint] { minuteMode ? minutes : seconds }
    private var tint: Color { meter.replayColor(scheme) }
    private var title: String {
        guard minuteMode else { return meter.title + " · 前后 30 秒" }
        return meter.title + (meter == .write ? " · 分钟均值" : " · 分钟峰值")
    }

    private struct Query: Equatable {
        let id: UUID
        let lastMinute: Date
        let enabled: Bool
    }
    private var query: Query {
        Query(
            id: event.id, lastMinute: min(interval.end, ReplayRange(tick).center),
            enabled: model.preferences.history)
    }
    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 7) {
                Menu {
                    ForEach([Meter.cpu, .pressure, .temperature, .write, .memory, .swap, .gpu]) { k in
                        Button {
                            replay.selectMetric(k)
                        } label: {
                            Label(k.title, systemImage: k == meter ? "checkmark" : k.symbol)
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(title)
                        Image(systemName: "chevron.down").font(.caption2)
                    }.fixedSize()
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("更多指标，包括内存占用、换出和 GPU")
                if eventID == event.id, let reading = hovered ?? selectedPoint {
                    Text(stamp(reading.time) + "  " + meter.display(reading[meter]))
                        .foregroundStyle(tint).fontWeight(.semibold).monospacedDigit().lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                if !seconds.isEmpty && !minutes.isEmpty {
                    Picker("趋势粒度", selection: $showMinutes) {
                        Text("秒级").tag(false)
                        Text("分钟").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 110)
                }
                if episode.end != nil {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(.orange.opacity(0.24)).frame(
                            width: 10, height: 10)
                        Text("高负载时段")
                    }.fixedSize()
                }
            }.font(.caption).foregroundStyle(.secondary).frame(height: 22)
            if eventID == event.id, points.contains(where: { $0[meter] != nil }) {
                plot
                HStack {
                    Text(stamp(points.first?.time))
                    Spacer()
                    if points.count > 3, let first = points.first, let last = points.last {
                        Text(
                            stamp(first.time.addingTimeInterval(last.time.timeIntervalSince(first.time) / 2)))
                        Spacer()
                    }
                    if points.count > 1 { Text(stamp(points.last?.time)) }
                }.font(.caption.monospacedDigit()).foregroundStyle(.secondary).padding(
                    .trailing, TrendPlot.axisWidth)
            } else {
                Text(
                    eventID != event.id
                        ? "正在读取附近记录…" : failed ? "无法读取附近的历史记录" : "这一时段没有可用的" + meter.title + "趋势"
                )
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity).frame(
                    height: height + 18)
            }
        }.task(id: query) {
            let range = interval
            if eventID != event.id {
                seconds = model.replaySamples(at: event.time)
                hovered = nil
                minutes = []
                failed = false
                eventID = event.id
            }
            guard model.preferences.history else {
                minutes = []
                return
            }
            // Coalesce rapid arrow-key navigation. A slow reply must never overwrite a newer page.
            do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
            let result: Result<[Report], Error> = await withCheckedContinuation { reply in
                model.worker.fetch(days: false, from: range.start, through: range.end) {
                    reply.resume(returning: $0)
                }
            }
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let reports):
                minutes = range.points(reports)
                failed = false
            case .failure:
                minutes = []
                failed = true
            }
        }
        .onValueChange(of: tick) { time in
            if abs(time.timeIntervalSince(event.time)) <= 33 && eventID == event.id {
                seconds = model.replaySamples(at: event.time)
            }
        }
        .onValueChange(of: minuteMode) { _ in hovered = nil }
    }

    private var selectedPoint: SamplePoint? {
        let when = minuteMode ? interval.center : event.time
        return points.first(where: { $0.time == when })
    }
    private func stamp(_ date: Date?) -> String {
        guard let date else { return "—" }
        return minuteMode ? String(date.timeText.prefix(5)) : date.timeText
    }
    private var plot: some View {
        let peak = points.compactMap { $0[meter] }.max() ?? 1
        let scale = ([Meter.cpu, .memory, .pressure, .gpu].contains(meter) ? 100.0 : max(1, peak * 1.15))
        let first = points.first?.time ?? event.time
        let duration = max(1, (points.last?.time ?? first).timeIntervalSince(first))
        return GeometryReader { geo in
            let width = max(1, geo.size.width - TrendPlot.axisWidth)
            let x: (Date) -> CGFloat = { date in
                min(width, max(0, date.timeIntervalSince(first) / duration * width))
            }
            ZStack(alignment: .topLeading) {
                if let end = episode.end {
                    let left = x(episode.first.time)
                    Rectangle().fill(.orange.opacity(0.10)).frame(width: max(0, x(end) - left)).offset(
                        x: left)
                }
                TrendPlot(
                    size: geo.size, points: points, meter: meter, secondary: nil, detailed: true,
                    ink: tint, comparison: nil, floor: 0, ceiling: scale, maximumGap: minuteMode ? 60 : 5
                )
                .equatable().frame(width: geo.size.width, height: geo.size.height)
                if let point = hovered ?? selectedPoint, let value = point[meter] {
                    let pos = x(point.time)
                    Path { line in
                        line.move(to: CGPoint(x: pos, y: 0))
                        line.addLine(to: CGPoint(x: pos, y: height))
                    }.stroke(tint.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    Circle().fill(tint).frame(width: 8, height: 8)
                        .overlay(Circle().stroke(.background, lineWidth: 1.5))
                        .position(x: pos, y: height * (1 - value / scale))
                }
            }.contentShape(Rectangle())
                .onContinuousHover { phase in
                    var next: SamplePoint?
                    if case .active(let location) = phase, location.x <= width {
                        next = points.sample(atFraction: location.x / width, tolerance: minuteMode ? 30 : 5)
                    }
                    if next?.time != hovered?.time { hovered = next }
                }
        }.frame(height: height)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title + "，最高" + meter.display(peak))
    }
}
