import Foundation
import MacHealthGuardianCore

struct ReplaySnapshot: Equatable, Identifiable {
    let moment: ReplayMoment
    let detail: EventProcesses?
    var id: UUID { moment.id }
    var label: String {
        switch moment.kind {
        case .load, .pressure: "升高"
        case .mark: "标记"
        case .recovery: "回落"
        case .heat: "热警告"
        case .other: "记录"
        }
    }

    /// Keep the two endpoints. For a burst of marks, the currently selected one takes
    /// precedence over the default (latest) bookmark. Never combine different episodes.
    static func frames(in episode: ReplayEpisode, selected: UUID, events: [MonitorEvent]) -> [Self] {
        let all = episode.moments
        let moments: [ReplayMoment]
        if all.count > 3, let last = all.last {
            let middle = all.dropFirst().dropLast()
            let picked = middle.first { $0.id == selected } ?? middle.last { $0.kind == .mark } ?? middle.last
            moments = [episode.first, picked, last].compactMap { $0 }
        } else {
            moments = all
        }
        return moments.map { item in
            Self(moment: item, detail: events.first { $0.id == item.id }?.processes)
        }
    }
}

struct ProcessComparison {
    struct Span: Hashable {
        let from: Int
        let to: Int
    }
    struct Row: Identifiable {
        let id: Int
        let entry: EventProcesses.Entry
        var values: [Double?]
        var delta: Double?
    }
    let frames: [ReplaySnapshot]
    let resource: Resource

    var spans: [Span] {
        guard frames.count > 1 else { return [] }
        return frames.indices.flatMap { left in
            frames.indices.compactMap { right -> Span? in
                guard left < right, let a = frames[left].detail, let b = frames[right].detail,
                    a.sampledAt < b.sampledAt
                else { return nil }
                return Span(from: left, to: right)
            }
        }
    }

    func preferred(for selected: UUID) -> Span? {
        let choices = spans
        return choices.last { frames[$0.to].id == selected } ?? choices.first
    }

    func label(_ span: Span) -> String {
        frames[span.from].label + " → " + frames[span.to].label
    }

    /// A process that drops out of a top-N list has no known reading. In particular,
    /// never turn absence into a zero or join old snapshots by executable name.
    func rows(for span: Span, falling: Bool = false) -> [Row] {
        guard spans.contains(span) else { return [] }
        var lookup = [Int: Int]()
        var rows = [Row]()
        for (i, frame) in frames.enumerated() {
            for entry in frame.detail?[resource] ?? [] {
                guard let token = entry.token else { continue }
                let index = lookup[token] ?? rows.count
                if index == rows.count {
                    lookup[token] = index
                    rows.append(
                        Row(id: token, entry: entry, values: Array(repeating: nil, count: frames.count)))
                }
                guard rows[index].entry.name == entry.name else { continue }
                rows[index].values[i] = entry.value
            }
        }
        for i in rows.indices {
            if let a = rows[i].values[span.from], let b = rows[i].values[span.to] {
                rows[i].delta = b - a
            }
        }
        rows.removeAll { $0.values[span.from] == nil && $0.values[span.to] == nil }
        rows.sort { a, b in
            if let x = a.delta, let y = b.delta { return falling ? x < y : x > y }
            return a.delta != nil && b.delta == nil
        }
        return rows
    }
}
