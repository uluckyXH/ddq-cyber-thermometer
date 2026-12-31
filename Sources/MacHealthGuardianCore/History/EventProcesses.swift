import Foundation

public struct EventProcessLimits: Equatable, Sendable {
    public static let choices = [5, 10, 15, 20]
    public let processes: Int
    public let disk: Int

    public init(processes: Int = 10, disk: Int = 5) {
        self.processes = Self.choices.contains(processes) ? processes : 10
        self.disk = Self.choices.contains(disk) ? disk : 5
    }

    public subscript(_ kind: Resource) -> Int {
        kind == .read || kind == .write ? disk : processes
    }
}

/// Only a short label and a per-launch matching token are added to the old snapshot format.
/// Never persist PIDs, start times, executable paths or arguments.
public struct EventProcesses: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public let name: String
        public let value: Double
        public let origin: String?
        public let token: Int?
        init(_ row: Contributor, origin: String?) {
            let leaf =
                row.name == "PID \(row.id)"
                ? "未知进程" : row.name.split(separator: "/").last.map(String.init) ?? "进程"
            name = String(
                leaf.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(48))
            value = row.value
            self.origin = origin
            if let startedAt = row.startedAt, startedAt > 0 {
                // Hasher uses a fresh seed per process. Match two stored snapshots only
                // when the same monitor session observed the very same process lifetime.
                var hasher = Hasher()
                hasher.combine(row.id)
                hasher.combine(startedAt)
                token = hasher.finalize()
            } else {
                token = nil
            }
        }
    }
    public let sampledAt: Date
    public let cpu: [Entry]
    public let memory: [Entry]
    public let read: [Entry]
    public let write: [Entry]

    public init(sampledAt: Date, rankings: [Resource: [Contributor]], limits: EventProcessLimits = .init()) {
        self.init(sampledAt: sampledAt, rankings: rankings, limits: limits, resolve: ProcessOrigin.lookup)
    }
    init(
        sampledAt: Date, rankings: [Resource: [Contributor]], limits: EventProcessLimits,
        resolve: (Contributor) -> String?
    ) {
        self.sampledAt = sampledAt
        var origins = [Int32: String]()
        func top(_ key: Resource) -> [Entry] {
            (rankings[key] ?? []).lazy.filter { $0.value.isFinite && $0.value > 0 }.prefix(limits[key]).map {
                row in
                let label = origins[row.id] ?? resolve(row) ?? ""
                origins[row.id] = label
                return Entry(row, origin: label.isEmpty ? nil : label)
            }
        }
        cpu = top(.cpu)
        memory = top(.memory)
        read = top(.read)
        write = top(.write)
    }

    public subscript(_ kind: Resource) -> [Entry] {
        switch kind {
        case .cpu: cpu
        case .memory: memory
        case .read: read
        case .write: write
        case .growth: []
        }
    }

    public static func capture(limits: EventProcessLimits = .init()) async throws -> EventProcesses {
        let sampler = ProcessCPUSampler()
        let base = try sampler.sample()
        try await Task.sleep(for: .seconds(1))
        try Task.checkCancellation()
        let current = try sampler.sample(reusing: base)
        let time = Date()
        var table = [Resource: [Contributor]]()
        for key in [Resource.cpu, .memory, .read, .write] {
            table[key] = current.ranking(key, since: base, limit: limits[key])
        }
        return EventProcesses(sampledAt: time, rankings: table, limits: limits)
    }
}
