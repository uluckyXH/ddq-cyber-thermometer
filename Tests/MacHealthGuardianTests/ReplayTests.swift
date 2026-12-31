import AppKit
import XCTest
@testable import MacHealthGuardian
@testable import MacHealthGuardianCore

final class ReplayTests: XCTestCase {
    @MainActor
    func testClosingReplayCanBeInterruptedAndReleasesPages() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DDQ_LIVE"] == "1", "Local AppKit test")
        _ = NSApplication.shared
        let suite = "DDQ-reopen-" + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let model = MonitorModel(defaults: prefs, root: folder)
        model.screen = .history
        let window = MonitorWindow(model: model, mode: .detail)
        defer {
            window.close()
            model.stop()
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        window.orderBack(nil)
        if !WindowMotion.reduced {
            window.performClose(nil)
            try await Task.sleep(for: .milliseconds(30))
            window.transition(to: .detail)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(window.isVisible)
            XCTAssertEqual(window.alphaValue, 1, accuracy: 0.01)
            XCTAssertEqual(window.retainedLayouts, [.detail])
        }
        window.performClose(nil)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(window.retainedLayouts.isEmpty)
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ offset: Double, _ reason: String, pressure: Double = 40) -> MonitorEvent {
        let point = SamplePoint(
            time: start.addingTimeInterval(offset), uptime: offset,
            values: [.cpu: 94, .pressure: pressure, .temperature: 71, .write: 200, .swap: 5])
        return MonitorEvent(point, reason: reason)
    }

    func testOneIncidentIncludesBookmarkAndRecovery() throws {
        var selection = ReplaySelection()
        let start = event(0, "持续高负载"), mark = event(4, "刚才卡了"), end = event(15, "负载已回落")
        selection.reload([end, mark, start])
        let row = try XCTUnwrap(selection.current)
        XCTAssertEqual(selection.episodes.count, 1)
        XCTAssertEqual(row.moments.map(\.id), [start.id, mark.id, end.id])
        XCTAssertEqual(row.end, end.time)
        XCTAssertEqual(selection.selected, mark.id)
        selection.selectMetric(.pressure)
        XCTAssertEqual(selection.ranking, .memory)
        selection.ranking = .read
        selection.step(try XCTUnwrap(row.moments.last))
        XCTAssertEqual(selection.selected, end.id)
        XCTAssertEqual(selection.ranking, .read)
        XCTAssertEqual(selection.meter, .pressure)
        selection.selectMetric(.write)
        XCTAssertEqual(selection.ranking, .write)
        XCTAssertEqual(mark.reading(.swap), 5)
        XCTAssertNil(mark.reading(.gpu))
    }

    func testSelectionStaysOnOlderEntryUnlessExplicitlyMarked() {
        let older = event(0, "偏热"), end = event(17, "负载已回落"), recent = event(22, "持续高负载", pressure: 91)
        var selection = ReplaySelection()
        selection.reload([end, older])
        XCTAssertEqual(selection.meter, .temperature)
        selection.reload([recent, end, older])
        XCTAssertEqual(selection.selected, older.id)
        selection.move(-1)
        XCTAssertEqual(selection.selected, recent.id)
        XCTAssertEqual(selection.ranking, .memory)
        selection.move(-1)
        XCTAssertEqual(selection.selected, recent.id)
        selection.move(1)
        let mark = event(25, "刚才卡了")
        selection.reload([mark, recent, end, older], focus: mark.id)
        XCTAssertEqual(selection.selected, mark.id)
        XCTAssertEqual(selection.current?.first.id, recent.id)
        selection.reload([recent])
        XCTAssertEqual(selection.selected, recent.id)
        selection.reload([])
        XCTAssertNil(selection.current)
        XCTAssertNil(selection.selected)
    }

    func testRapidMarksHeatAndIndependentDiskWarnings() throws {
        let first = event(0, "持续高负载"), thermal = event(20, "过热")
        let a = event(21, "刚才卡了"), b = event(21, "刚才卡了"), disk = event(22, "启动盘可用空间不足 10 GB")
        let resumed = event(30, "持续高负载"), end = event(38, "负载已回落")
        let groups = ReplayEpisode.group([end, resumed, disk, b, a, thermal, first])
        XCTAssertEqual(groups.count, 2)
        let row = try XCTUnwrap(groups.first)
        XCTAssertEqual(row.moments.map(\.id), [first.id, thermal.id, a.id, b.id, resumed.id, end.id])
        XCTAssertEqual(row.preferred.id, b.id)
        XCTAssertEqual(groups.last?.first.suggested, .write)
        XCTAssertEqual(ReplayEpisode.group([b, a]).first?.id, b.id)
    }

    func testMissingAndDiscontinuousEventsDoNotInventADuration() {
        let events = [
            event(0, "负载已回落"), event(1, "刚才卡了"), event(3, "持续高负载"),
            event(4, "持续高负载"), event(4900, "负载已回落"), event(4901, "旧版事件"),
        ]
        let rows = ReplayEpisode.group(events.reversed())
        XCTAssertEqual(rows.count, events.count)
        XCTAssertTrue(rows.allSatisfy { $0.end == nil })
        XCTAssertEqual(ReplayEpisode.group([event(-5, "负载已回落"), event(1, "偏热")]).count, 2)
    }

    func testReportWindowHasExactBoundAndDistinguishesPeaksFromRates() throws {
        let range = ReplayRange(start.addingTimeInterval(59))
        let records = (-10...10).map { offset -> Report in
            let time = start.addingTimeInterval(Double(offset) * 60)
            var row = Report(start: time)
            row.add(
                SamplePoint(time: time, uptime: 1, values: [.cpu: 92, .read: 1, .write: 400, .pressure: 56]),
                .heavy, 1)
            row.add(
                SamplePoint(time: time, uptime: 3, values: [.cpu: 40, .read: 2, .write: 100, .pressure: 72]),
                .normal, 2)
            return row
        }
        let values = range.points(records)
        XCTAssertEqual(values.count, 17)
        XCTAssertEqual(values.first?.time, range.start)
        XCTAssertEqual(values.last?.time, range.end)
        XCTAssertEqual(values[8].time, start)
        XCTAssertEqual(values[8][.cpu], 92)
        XCTAssertEqual(values[8][.pressure], 72)
        XCTAssertEqual(values[8][.write], 200)
        XCTAssertNil(values[8][.gpu])
        XCTAssertNil([values[0], values[2]].sample(atFraction: 0.5, tolerance: 30))
        XCTAssertNotNil(values.sample(atFraction: 0.03, tolerance: 30))
        let chart = PlotPath(
            points: values, meter: .cpu, size: CGSize(width: 160, height: 100),
            start: range.start, duration: 960, floor: 0, ceiling: 100, maximumGap: 60)
        XCTAssertEqual(chart.line.boundingBox.width, 160)
    }

    func testSecondSamplesExcludeUnrelatedAndEvictedPoints() {
        var window = SampleWindow(capacity: 100)
        for i in 0...180 {
            window.add(
                SamplePoint(time: start.addingTimeInterval(Double(i)), uptime: Double(i), values: [.cpu: 7]))
        }
        let points = window.samples(around: start.addingTimeInterval(130), radius: 30)
        XCTAssertEqual(points.count, 61)
        XCTAssertEqual(points.first?.uptime, 100)
        XCTAssertEqual(points.last?.uptime, 160)
        XCTAssertTrue(window.samples(around: start, radius: 30).isEmpty)
    }

    @MainActor func testReturnPathAndNoContinuousProcessScans() async {
        let suite = "DDQ-replay-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let model = MonitorModel(
            defaults: defaults, root: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        defer {
            model.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        model.selectScreen(.today)
        model.selectScreen(.history)
        model.setVisible("window", true)
        model.selectScreen(.history)
        XCTAssertEqual(model.beforeReplay, .today)
        XCTAssertFalse(model.scanning)
        model.setVisible("window", false)
    }
}
