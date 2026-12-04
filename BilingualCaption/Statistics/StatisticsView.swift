import SwiftUI
import Foundation

final class StatisticsState: ObservableObject {
    @Published var totalSessions: Int = 0
    @Published var totalDurationMin: Int = 0
    @Published var sessionsByDay: [String: Int] = [:]
    @Published var languageDistribution: [String: Int] = [:]
    @Published var storageUsedMB: Double = 0

    private let sessionsDir: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("BilingualCaption/sessions")
    }()

    func refresh() {
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: sessionsDir, includingPropertiesForKeys: [.creationDateKey, .fileSizeKey],
            options: .skipsHiddenFiles) else {
            totalSessions = 0; return
        }

        totalSessions = dirs.count
        totalDurationMin = dirs.count * 15

        var byDay: [String: Int] = [:]
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"
        var storage: Double = 0
        var langDist: [String: Int] = [:]

        for dir in dirs {
            if let date = try? dir.resourceValues(forKeys: [.creationDateKey]).creationDate {
                byDay[fmt.string(from: date), default: 0] += 1
            }
            if let enumerator = FileManager.default.enumerator(at: dir,
                includingPropertiesForKeys: [.fileSizeKey]) {
                for case let fileURL as URL in enumerator {
                    let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    storage += Double(size) / 1024 / 1024
                }
            }
            let metaURL = dir.appendingPathComponent("session_meta.json")
            if let data = try? Data(contentsOf: metaURL),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let mode = json["language_mode"] as? String {
                langDist[mode, default: 0] += 1
            }
        }
        sessionsByDay = byDay
        storageUsedMB = storage
        languageDistribution = langDist
    }
}

struct StatisticsView: View {
    @StateObject private var stats = StatisticsState()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 16) {
                    StatCard(title: "总会话数", value: "\(stats.totalSessions)", icon: "mic.circle.fill", color: .blue)
                    StatCard(title: "总时长（估算）", value: "\(stats.totalDurationMin) 分", icon: "clock.fill", color: .green)
                    StatCard(title: "存储占用", value: String(format: "%.1f MB", stats.storageUsedMB), icon: "externaldrive.fill", color: .orange)
                }
                .padding(.horizontal)

                VStack(alignment: .leading, spacing: 8) {
                    Text("近30天使用情况").font(.headline).padding(.horizontal)
                    CalendarHeatmapView(data: stats.sessionsByDay).padding(.horizontal)
                }

                if !stats.languageDistribution.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("语言分布").font(.headline).padding(.horizontal)
                        HStack(spacing: 16) {
                            ForEach(Array(stats.languageDistribution.sorted(by: { $0.value > $1.value })), id: \.key) { key, count in
                                VStack {
                                    Text("\(count)").font(.title2.bold())
                                    Text(key).font(.caption).foregroundColor(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding()
                                .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.1)))
                            }
                        }
                        .padding(.horizontal)
                    }
                }

                if stats.totalSessions == 0 {
                    VStack(spacing: 12) {
                        Image(systemName: "chart.bar").font(.system(size: 48)).foregroundColor(.secondary)
                        Text("暂无会话数据").foregroundColor(.secondary)
                        Text("开始录制后统计数据将在此显示").font(.caption).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                }
            }
            .padding(.vertical)
        }
        .navigationTitle("统计")
        .onAppear { stats.refresh() }
        .toolbar {
            ToolbarItem {
                Button { stats.refresh() } label: { Image(systemName: "arrow.clockwise") }
            }
        }
    }
}

struct StatCard: View {
    let title: String; let value: String; let icon: String; let color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Image(systemName: icon).foregroundColor(color); Spacer() }
            Text(value).font(.title.bold())
            Text(title).font(.caption).foregroundColor(.secondary)
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.08)))
    }
}

struct CalendarHeatmapView: View {
    let data: [String: Int]

    private var last30Days: [(date: String, count: Int)] {
        let cal = Calendar.current
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"
        return (0..<30).reversed().map { offset in
            let date = cal.date(byAdding: .day, value: -offset, to: Date())!
            let key = fmt.string(from: date)
            return (key, data[key] ?? 0)
        }
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 10), spacing: 4) {
            ForEach(last30Days, id: \.date) { item in
                RoundedRectangle(cornerRadius: 3)
                    .fill(item.count == 0
                          ? Color.secondary.opacity(0.1)
                          : Color.accentColor.opacity(min(1.0, Double(item.count) * 0.3 + 0.2)))
                    .frame(height: 20)
                    .help("\(item.date): \(item.count) 次")
            }
        }
    }
}
