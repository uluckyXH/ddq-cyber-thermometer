import XCTest
@testable import MacHealthGuardian
@testable import MacHealthGuardianCore

final class ProcessComparisonTests: XCTestCase {
    let time = Date(timeIntervalSince1970: 1_800_000_000)
    private func event(_ offset: TimeInterval, _ reason: String, _ entries: [(Int32, UInt64, Double)])
        -> MonitorEvent
    {
        let date = time.addingTimeInterval(offset)
        var e = MonitorEvent(SamplePoint(time: date, uptime: offset, values: [.cpu: 88]), reason: reason)
        let rows = entries.map { Contributor(id: $0.0, name: "node", value: $0.2, startedAt: $0.1) }
        e.processes = EventProcesses(sampledAt: date, rankings: [.cpu: rows, .memory: rows], limits: .init())
        { "项目 · demo\($0.id)" }
        return e
    }

    func testNamesCollidePIDIsReusedAndOneEntryDropsOut() throws {
        let a = event(0, "持续高负载", [(1, 10, 30), (2, 7, 20), (3, 3, 8), (4, 1, 4)])
        let b = event(5, "刚才卡了", [(2, 7, 90), (3, 4, 87), (1, 10, 10)])
        let c = event(20, "负载已回落", [(2, 7, 25), (1, 10, 12)])
        let all = [c, b, a]
        let row = try XCTUnwrap(ReplayEpisode.group(all).first)
        let frames = ReplaySnapshot.frames(in: row, selected: b.id, events: all)
        let comparison = ProcessComparison(frames: frames, resource: .cpu)
        let span = try XCTUnwrap(comparison.preferred(for: b.id))
        XCTAssertEqual(comparison.spans.count, 3)
        XCTAssertEqual(comparison.label(span), "升高 → 标记")
        let rows = comparison.rows(for: span)
        XCTAssertEqual(rows.count, 5)
        XCTAssertEqual(rows.first?.entry.origin, "项目 · demo2")
        XCTAssertEqual(rows.first?.values, [20, 90, 25])
        XCTAssertEqual(rows.compactMap(\.delta), [70, -20])
        XCTAssertEqual(comparison.rows(for: span, falling: true).first?.delta, -20)
        let recovery = try XCTUnwrap(comparison.preferred(for: c.id))
        XCTAssertEqual(comparison.label(recovery), "标记 → 回落")
        XCTAssertEqual(comparison.rows(for: recovery, falling: true).first?.delta, -65)
        XCTAssertEqual(comparison.rows(for: .init(from: 0, to: 2)).first?.delta, 5)
    }

    func testRepeatedSnapshotsAndMissingLegacyIdentityNeverCreateDeltas() throws {
        let a = event(0, "持续高负载", [(2, 8, 3)])
        var b = event(3, "刚才卡了", [(2, 8, 30)])
        let row = try XCTUnwrap(ReplayEpisode.group([b, a]).first)
        func compare() -> ProcessComparison {
            ProcessComparison(
                frames: ReplaySnapshot.frames(in: row, selected: b.id, events: [b, a]), resource: .memory)
        }
        b.processes = a.processes
        XCTAssertTrue(compare().spans.isEmpty)
        b.processes = nil
        XCTAssertTrue(compare().spans.isEmpty)
        b.processes = EventProcesses(
            sampledAt: time.addingTimeInterval(3),
            rankings: [.memory: [.init(id: 2, name: "node", value: 20)]])
        let result = compare()
        XCTAssertTrue(result.rows(for: try XCTUnwrap(result.spans.first)).allSatisfy { $0.delta == nil })
    }

    func testSelectedBookmarkAmongManyMarksKeepsEndpoints() throws {
        let a = event(0, "持续高负载", []), b = event(3, "刚才卡了", []), c = event(8, "刚才卡了", []),
            d = event(11, "负载已回落", [])
        let events = [d, c, b, a]
        let row = try XCTUnwrap(ReplayEpisode.group(events).first)
        XCTAssertEqual(
            ReplaySnapshot.frames(in: row, selected: b.id, events: events).map(\.id), [a.id, b.id, d.id])
        XCTAssertEqual(
            ReplaySnapshot.frames(in: row, selected: d.id, events: events).map(\.id), [a.id, c.id, d.id])
    }

    @MainActor func testSettingsPersistWithoutResettingOlderProfiles() throws {
        let suite = "DDQ-ranks-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        var options = MonitorSettings()
        options.font = 12
        options.quota = 256
        defaults.set(try JSONEncoder().encode(options), forKey: MonitorSettings.key)
        let model = MonitorModel(defaults: defaults, root: folder)
        defer { model.stop() }
        XCTAssertEqual(model.preferences.font, 12)
        XCTAssertEqual(model.preferences.quota, 256)
        XCTAssertEqual(model.processes.eventLimits, .init(processes: 10, disk: 5))
        model.preferences.eventProcessCount = 20
        model.preferences.eventDiskCount = 15
        XCTAssertEqual(MonitorSettings.load(defaults).eventLimits, .init(processes: 20, disk: 15))
        XCTAssertEqual(model.processes.eventLimits, model.preferences.eventLimits)
        model.preferences.names = false
        XCTAssertNil(model.processes.eventLimits)
        XCTAssertFalse(model.scanning)
    }

    @MainActor func testEventReusesExpandedLiveTableAndHonorsPrivacy() async throws {
        let suite = "DDQ-reuse-\(UUID())"
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let model = MonitorModel(defaults: prefs, root: folder)
        defer {
            model.stop()
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        model.start()
        model.ingest(.placeholder)
        let rows = (1...22).map { Contributor(id: Int32($0), name: "test", value: Double(50 - $0)) }
        model.processes.onRanks?([.cpu: rows, .memory: rows, .read: rows, .write: rows])
        model.bookmark()
        XCTAssertTrue(model.pendingEvents.isEmpty)
        for _ in 0..<60 where model.archive.events.first?.processes == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let captured = try XCTUnwrap(model.archive.events.first?.processes)
        XCTAssertEqual(captured.cpu.count, 10)
        XCTAssertEqual(captured.read.count, 5)
        model.preferences.names = false
        for _ in 0..<60 where model.archive.events.first?.processes != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(model.archive.events.first?.processes)
        XCTAssertNil(model.archive.events.first?.process)
    }
}
