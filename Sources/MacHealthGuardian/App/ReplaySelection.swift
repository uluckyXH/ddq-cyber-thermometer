import Foundation
import MacHealthGuardianCore

/// The archive stores transitions newest first. Only keep identifiers and display metadata
/// in the list so clearing process history cannot leave a second copy in the replay view.
struct ReplayMoment: Identifiable, Equatable {
    enum Kind: Equatable {
        case load, pressure, heat, recovery, mark, other
    }

    let id: UUID
    let time: Date
    let kind: Kind
    let reason: String
    let suggested: Meter

    init(_ event: MonitorEvent) {
        id = event.id
        time = event.time
        reason = event.reason
        let pressure = (event.pressure ?? 0) >= 80
        switch event.reason {
        case "持续高负载": kind = pressure ? .pressure : .load
        case "偏热", "过热": kind = .heat
        case "刚才卡了": kind = .mark
        case "负载已回落": kind = .recovery
        default: kind = .other
        }
        switch kind {
        case .heat: suggested = .temperature
        case .pressure: suggested = .pressure
        case .load: suggested = .cpu
        default:
            if reason.hasPrefix("启动盘") {
                suggested = .write
            } else if pressure {
                suggested = .pressure
            } else if event.cpu != nil {
                suggested = .cpu
            } else if event.temperature != nil {
                suggested = .temperature
            } else {
                suggested = event.pressure != nil ? .pressure : .write
            }
        }
    }

    var label: String {
        switch kind {
        case .mark: "我的标记"
        case .heat: "热警告"
        case .load, .pressure: "负载升高"
        case .recovery: "负载回落"
        case .other: reason
        }
    }
}

struct ReplayEpisode: Identifiable, Equatable {
    let first: ReplayMoment
    private(set) var rest: [ReplayMoment] = []
    var id: UUID { first.id }
    var moments: [ReplayMoment] { [first] + rest }
    private var latestLoad: ReplayMoment { rest.last(where: { $0.kind != .mark }) ?? first }
    var preferred: ReplayMoment { rest.last(where: { $0.kind == .mark }) ?? first }
    var end: Date? { rest.last?.kind == .recovery ? rest.last?.time : nil }
    var title: String {
        switch first.kind {
        case .heat: "系统热警告"
        case .pressure: "内存压力偏高"
        case .load: "CPU 持续高负载"
        case .mark: "手动标记"
        default: first.reason
        }
    }

    func contains(_ id: UUID) -> Bool { self.id == id || rest.contains { $0.id == id } }

    static func group(_ events: [MonitorEvent]) -> [ReplayEpisode] {
        var rows = [ReplayEpisode]()
        var open: Int?
        for event in events.reversed() {
            let moment = ReplayMoment(event)
            // An interrupted session has no reliable end. Don't pair an orphaned
            // transition with an unrelated mark hours later, or across clock changes.
            if let index = open {
                let row = rows[index]
                if moment.time < (row.rest.last ?? row.first).time
                    || moment.time.timeIntervalSince(row.first.time) > 3600
                {
                    open = nil
                }
            }
            switch moment.kind {
            case .load, .pressure, .heat:
                // A heat warning can interrupt and then return to the same sustained load.
                if let index = open,
                    (rows[index].latestLoad.kind == .heat) != (moment.kind == .heat)
                {
                    rows[index].rest.append(moment)
                } else {
                    open = rows.count
                    rows.append(ReplayEpisode(first: moment))
                }
            case .recovery, .mark:
                if let index = open {
                    rows[index].rest.append(moment)
                } else {
                    rows.append(ReplayEpisode(first: moment))
                }
                if moment.kind == .recovery { open = nil }
            case .other: rows.append(ReplayEpisode(first: moment))
            }
        }
        return rows.reversed().sorted { ($0.rest.last ?? $0.first).time > ($1.rest.last ?? $1.first).time }
    }
}

struct ReplaySelection {
    private(set) var episodes = [ReplayEpisode]()
    private(set) var selected: UUID?
    var meter: Meter = .cpu
    var ranking: Resource = .cpu

    var current: ReplayEpisode? {
        guard let selected else { return nil }
        return episodes.first { $0.contains(selected) }
    }

    mutating func reload(_ events: [MonitorEvent], focus target: UUID? = nil) {
        episodes = ReplayEpisode.group(events)
        if let target, let row = episodes.first(where: { $0.contains(target) }) {
            choose(row)
            selected = target
        } else if current == nil {
            if let row = episodes.first { choose(row) } else { selected = nil }
        }
    }

    mutating func choose(_ row: ReplayEpisode) {
        selected = row.preferred.id
        selectMetric(row.first.suggested)
    }

    mutating func step(_ moment: ReplayMoment) { selected = moment.id }

    mutating func move(_ direction: Int) {
        guard let current, let index = episodes.firstIndex(where: { $0.id == current.id }),
            episodes.indices.contains(index + direction)
        else { return }
        choose(episodes[index + direction])
    }

    mutating func selectMetric(_ value: Meter) {
        meter = value
        switch value {
        case .pressure, .memory, .swap: ranking = .memory
        case .write: ranking = .write
        default: ranking = .cpu
        }
    }
}

extension MonitorEvent {
    func reading(_ meter: Meter) -> Double? {
        switch meter {
        case .cpu: cpu
        case .temperature: temperature
        case .pressure: pressure
        case .write: write
        case .swap: swap
        default: nil
        }
    }
}
