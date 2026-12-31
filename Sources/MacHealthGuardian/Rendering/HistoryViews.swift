import SwiftUI
import MacHealthGuardianCore

struct DailyPage: View {
    @ObservedObject var model: MonitorModel
    @State private var days: [Report] = []
    @State private var selected: Date?
    private var report: Report? {
        guard let selected else { return model.archive.today }
        return days.first { $0.start == selected }
    }
    var body: some View {
        Group {
            HStack {
                Button("今天") { selected = nil }
                Menu("历史日报") {
                    if days.isEmpty { Text("暂无往期日报") }
                    ForEach(days.reversed(), id: \.start) { day in
                        Button(day.start.formatted(date: .abbreviated, time: .omitted)) {
                            selected = day.start
                        }
                    }
                }.frame(width: 135)
                Spacer()
                if let r = report {
                    Text(r.start.formatted(date: .long, time: .omitted)).foregroundStyle(.secondary)
                }
            }
            if let r = report {
                SectionBox("记录时长 · " + duration(r.seconds)) {
                    InfoRow(
                        "CPU 平均 / 峰值", Meter.cpu.display(r.meanCPU) + " / " + Meter.cpu.display(r.peakCPU))
                    InfoRow(
                        "芯片温度平均 / 峰值",
                        Meter.temperature.display(r.meanTemperature) + " / "
                            + Meter.temperature.display(r.temperature))
                    InfoRow(
                        "GPU 平均 / 峰值", Meter.gpu.display(r.meanGPU) + " / " + Meter.gpu.display(r.peakGPU))
                    InfoRow("内存峰值", Meter.memory.display(r.peakMemory))
                    InfoRow("高负载时长（含热警告）", duration(r.highSeconds))
                    InfoRow("系统热警告", duration(r.hotSeconds))
                    InfoRow("系统能耗", r.wattHours.map { String(format: "%.2f Wh", $0) } ?? "—")
                }
                SectionBox("累计流量") {
                    InfoRow(
                        "接收 / 发送",
                        r.networkSeconds > 0
                            ? formatBytes(r.downloaded) + " / " + formatBytes(r.uploaded) : "—")
                    InfoRow(
                        "读取 / 写入",
                        r.diskSeconds > 0 ? formatBytes(r.read) + " / " + formatBytes(r.written) : "—")
                    InfoRow("网络 / 磁盘记录时长", duration(r.networkSeconds) + " / " + duration(r.diskSeconds))
                    Text("仅统计有效采样区间。休眠、关机和监控未运行的时段不会补算。").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("等待第一个完整采样区间…").foregroundStyle(.secondary)
            }
            if selected == nil { SectionBox("当前 CPU 占用前三") { RankList(model: model) } }
        }
        .onAppear(perform: load)
    }
    private func load() {
        model.worker.fetch(days: true) { result in
            switch result {
            case .success(let reports): days = reports.filter { !Calendar.current.isDateInToday($0.start) }
            case .failure(let error): model.notice = error.localizedDescription
            }
        }
    }
}
