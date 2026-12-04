import SwiftUI
import Foundation

struct BackupView: View {
    private var sessionsDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("BilingualCaption/sessions")
    }

    private var sessions: [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: sessionsDir,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
            options: .skipsHiddenFiles
        ).sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
            let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
            return da > db
        }) ?? []
    }

    var body: some View {
        Group {
            if sessions.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "externaldrive")
                        .font(.system(size: 48))
                        .foregroundColor(.secondary)
                    Text("暂无备份记录")
                        .font(.title3)
                        .foregroundColor(.secondary)
                    Text("录音结束后会自动保存到此处")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(sessions, id: \.path) { url in
                    HStack(spacing: 10) {
                        Image(systemName: "waveform")
                            .foregroundColor(.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sessionTitle(for: url))
                                .font(.headline)
                            if let date = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) {
                                Text(date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        Button("打开") { NSWorkspace.shared.open(url) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .navigationTitle("备份")
    }

    private func sessionTitle(for url: URL) -> String {
        let name = url.lastPathComponent
        // 尝试解析 "yyyy-MM-dd_HHmmss" 或 ISO 格式目录名
        let fmts = ["yyyy-MM-dd_HHmmss", "yyyy-MM-dd HH:mm:ss", "yyyyMMdd_HHmmss"]
        for fmt in fmts {
            let df = DateFormatter()
            df.dateFormat = fmt
            if let d = df.date(from: name) {
                let out = DateFormatter()
                out.dateFormat = "yyyy-MM-dd HH:mm"
                return "会议 " + out.string(from: d)
            }
        }
        // 回退：用创建日期
        if let date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate {
            let out = DateFormatter()
            out.dateFormat = "yyyy-MM-dd HH:mm"
            return "会议 " + out.string(from: date)
        }
        return name
    }
}
