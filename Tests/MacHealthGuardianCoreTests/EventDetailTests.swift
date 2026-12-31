import XCTest
@testable import MacHealthGuardianCore

final class EventDetailTests: XCTestCase {
    func testIndependentLimitsAndSingleLookupPerRankedProcess() throws {
        let entries = (1...28).map {
            Contributor(id: Int32($0), name: "node", value: Double(30 - $0), startedAt: 3)
        }
        let table = [Resource.cpu: entries, .memory: entries, .read: entries, .write: entries]
        var lookups = 0
        let snapshot = EventProcesses(sampledAt: Date(), rankings: table, limits: .init()) { _ in
            lookups += 1
            return "项目 · Demo"
        }
        XCTAssertEqual(
            [snapshot.cpu.count, snapshot.memory.count, snapshot.read.count, snapshot.write.count],
            [10, 10, 5, 5])
        XCTAssertEqual(lookups, 10)
        XCTAssertEqual(snapshot.cpu.first?.origin, "项目 · Demo")
        XCTAssertEqual(snapshot.cpu.first?.token, snapshot.write.first?.token)
        let encoded = try JSONEncoder().encode(snapshot)
        for privateField in ["\"id\":", "\"pid\":", "\"startedAt\":", "/Users/", "/Volumes/"] {
            XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains(privateField))
        }
        XCTAssertEqual(try JSONDecoder().decode(EventProcesses.self, from: encoded), snapshot)
        for n in EventProcessLimits.choices {
            let configured = EventProcesses(
                sampledAt: Date(), rankings: table, limits: .init(processes: n, disk: 25 - n)
            ) { _ in nil }
            XCTAssertEqual(configured.cpu.count, n)
            XCTAssertEqual(configured.read.count, 25 - n)
        }
        XCTAssertEqual(EventProcessLimits(processes: -1, disk: 500), EventProcessLimits())
    }

    func testLegacyReadingAndNoZeroPadding() throws {
        let json = #"{"sampledAt":0,"cpu":[{"name":"node","value":12.3}],"memory":[],"read":[],"write":[]}"#
        let old = try JSONDecoder().decode(EventProcesses.self, from: Data(json.utf8))
        XCTAssertNil(old.cpu.first?.token)
        XCTAssertNil(old.cpu.first?.origin)
        let minimal = EventProcesses(
            sampledAt: Date(),
            rankings: [
                .cpu: [
                    Contributor(id: 111, name: "foo", value: 0), Contributor(id: 1, name: "PID 1", value: 10),
                ]
            ])
        XCTAssertEqual(minimal.cpu.map(\.name), ["未知进程"])
        XCTAssertEqual(minimal.write.count, 0)
    }

    func testRankCollectionRespectsLimitsWithoutExpandingLiveDefaults() {
        var old = [Int32: ProcessCPUReading](), now = [Int32: ProcessCPUReading]()
        for id in Int32(1)...30 {
            old[id] = ProcessCPUReading(name: "node", startedAt: 1, userTicks: 0, systemTicks: 1)
            now[id] = ProcessCPUReading(
                name: "node", startedAt: 1, userTicks: UInt64(id), systemTicks: 1, footprint: UInt64(id),
                read: UInt64(id), write: UInt64(id))
        }
        var ranks = ProcessRanks()
        _ = ranks.push(.init(uptimeTicks: 1, processes: old))
        let point = ProcessCPUSample(uptimeTicks: 1_000_001, processes: now)
        let captured = ranks.push(point, limits: .init(processes: 20, disk: 15))
        XCTAssertEqual(captured[.memory]?.count, 20)
        XCTAssertEqual(captured[.cpu]?.count, 20)
        XCTAssertEqual(captured[.read]?.count, 15)
        XCTAssertEqual(captured[.write]?.count, 15)
        XCTAssertEqual(captured[.cpu]?.first?.id, 30)
        XCTAssertEqual(captured[.cpu]?.first?.startedAt, 1)
        XCTAssertEqual(point.ranking(.cpu, since: .init(uptimeTicks: 1, processes: old)).count, 5)
    }

    func testOriginUsesOnlyWorkspaceAndOuterBundleLabels() {
        XCTAssertEqual(
            ProcessOrigin.application(
                in: "/Applications/Editor.app/Contents/Helpers/Worker.app/Contents/MacOS/Worker"), "Editor")
        XCTAssertEqual(
            ProcessOrigin.projectName(in: "/Volumes/Data/Repositories/Example/packages/web"), "Example")
        XCTAssertEqual(
            ProcessOrigin.projectName(in: "/work/Hello/.venv/bin/python", executable: true), "Hello")
        XCTAssertNil(ProcessOrigin.projectName(in: "/Volumes/Data/dev/runtimes/bin/node", executable: true))
        XCTAssertNil(ProcessOrigin.projectName(in: "/Users/example/Documents/private"))
        XCTAssertNil(ProcessOrigin.projectName(in: "/Users/example/Library/Projects/secret"))
        XCTAssertNil(ProcessOrigin.projectName(in: "/Users/example/Code/.private"))
        XCTAssertNil(ProcessOrigin.projectName(in: "/Users/example/Code/name@example.com"))
        XCTAssertTrue(ProcessOrigin.isRuntime("Python3.13"))
        XCTAssertTrue(ProcessOrigin.isRuntime("Electron"))
        XCTAssertFalse(ProcessOrigin.isRuntime("python-helper"))
        XCTAssertNil(ProcessOrigin.label(application: "Preview", project: nil, process: "Preview"))
    }

    func testLiveInterpreterWorkspace() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DDQ_LIVE"] == "1", "Local process origin test")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("Projects/ReplayDemo")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let job = Process()
        job.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        job.arguments = ["-B", "-c", "import time; time.sleep(8)"]
        job.currentDirectoryURL = dir
        try job.run()
        defer { if job.isRunning { job.terminate() } }
        try await Task.sleep(for: .milliseconds(400))
        let sample = try ProcessCPUSampler().sample()
        let pid = job.processIdentifier
        let reading = try XCTUnwrap(sample.processes[pid])
        let original = Contributor(id: pid, name: reading.name, value: 10, startedAt: reading.startedAt)
        XCTAssertTrue(ProcessOrigin.lookup(original)?.contains("ReplayDemo") == true)
        let reused = Contributor(id: pid, name: reading.name, value: 10, startedAt: reading.startedAt + 1)
        XCTAssertNil(ProcessOrigin.lookup(reused))
    }

    func testCustomLimits() {
        XCTAssertEqual(HistoryOptions(limitMB: 1).limit, 16_000_000)
        XCTAssertEqual(HistoryOptions(limitMB: 173).limit, 173_000_000)
        XCTAssertEqual(HistoryOptions(limitMB: 1200).limit, 1_000_000_000)
        XCTAssertEqual(HistoryOptions(days: 300, limitMB: 16).days, 14)
        XCTAssertEqual(HistoryOptions(days: 730, limitMB: 1000).days, 730)
    }

    func testTwentyEntryRoundTripAndRemovalOfAttribution() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date(), options = HistoryOptions(limitMB: 16, names: true)
        let rows = (1...24).map {
            Contributor(id: Int32($0), name: "node", value: Double(30 - $0), startedAt: UInt64($0 + 70))
        }
        let detail = EventProcesses(
            sampledAt: now, rankings: [.cpu: rows, .memory: rows, .read: rows, .write: rows],
            limits: .init(processes: 20, disk: 20)
        ) { _ in "项目 · Sample" }
        do {
            let store = HistoryStore(root: folder, options: options)
            store.prepare(at: now)
            var entry = MonitorEvent(SamplePoint(time: now, uptime: 1, values: [:]), reason: "刚才卡了")
            entry.processes = detail
            store.append(entry)
            XCTAssertNil(store.info.problem)
        }
        let read = HistoryStore(root: folder, options: options)
        read.prepare(at: now)
        let loaded = try XCTUnwrap(read.info.events.first?.processes)
        XCTAssertEqual(loaded, detail)
        XCTAssertEqual(loaded.write.count, 20)
        read.configure(.init(limitMB: 16, names: false), at: now)
        read.configure(options, at: now)
        XCTAssertNil(read.info.events.first?.processes)
    }

    func testAttachReopenPrivacyAndClear() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date(), opts = HistoryOptions(limitMB: 1000, names: true)
        let sample = SamplePoint(time: now, uptime: 12, values: [.temperature: 62, .cpu: 78])
        let store = HistoryStore(root: folder, options: opts)
        store.prepare(at: now)
        XCTAssertLessThan(store.info.bytes, 200_000)
        let e1 = MonitorEvent(sample, reason: "manual"), e2 = MonitorEvent(sample, reason: "thermal")
        store.append(e1)
        store.append(e2)
        let contributors = (1...5).map {
            Contributor(id: Int32($0), name: "/Users/example/Test\($0)", value: Double(100 - $0))
        }
        let detail = EventProcesses(
            sampledAt: now,
            rankings: [.cpu: contributors, .memory: contributors, .read: contributors, .write: contributors])
        XCTAssertEqual(detail.cpu.count, 5)
        XCTAssertEqual(detail.cpu.first?.name, "Test1")
        store.attach(detail, to: e1.id)
        store.attach(
            EventProcesses(sampledAt: now.addingTimeInterval(120), rankings: [.cpu: contributors]), to: e2.id)
        let reopened = HistoryStore(root: folder, options: opts)
        reopened.prepare(at: now)
        XCTAssertNil(reopened.info.problem)
        XCTAssertNil(reopened.info.events.first?.processes)
        XCTAssertEqual(reopened.info.events.last?.processes, detail)
        reopened.configure(.init(names: false), at: now)
        reopened.configure(opts, at: now)
        XCTAssertNil(reopened.info.events.last?.processes)
        XCTAssertNil(reopened.info.events.last?.process)
        reopened.clear()
        reopened.attach(detail, to: e1.id)
        XCTAssertTrue(reopened.info.events.isEmpty)
        XCTAssertEqual(reopened.info.bytes, 0)
    }

    func testEventCaptureCost() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DDQ_LIVE"] == "1", "Real process benchmark")
        let t = clock()
        let output = try await EventProcesses.capture()
        let used = 1000 * Double(clock() - t) / Double(CLOCKS_PER_SEC)
        print(
            "Event collector process CPU ms", used, "rank counts", output.cpu.count, output.memory.count,
            output.read.count, output.write.count)
        XCTAssertFalse(output.cpu.isEmpty)
        XCTAssertFalse(output.memory.isEmpty)
    }
}
