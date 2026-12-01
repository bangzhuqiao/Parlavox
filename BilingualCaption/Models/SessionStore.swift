import Foundation
import Combine

@MainActor
final class SessionStore: ObservableObject {
    static let shared = SessionStore()
    @Published var sessions: [Session] = []
    @Published var notes: [Note] = []

    private let baseDir: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("BilingualCaption", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private var sessionsFile: URL { baseDir.appendingPathComponent("sessions.json") }
    private var notesFile: URL { baseDir.appendingPathComponent("notes.json") }

    private init() {
        load()
    }

    private func load() {
        if let data = try? Data(contentsOf: sessionsFile),
           let decoded = try? JSONDecoder().decode([Session].self, from: data) {
            sessions = decoded
        }
        if let data = try? Data(contentsOf: notesFile),
           let decoded = try? JSONDecoder().decode([Note].self, from: data) {
            notes = decoded
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(sessions) {
            try? data.write(to: sessionsFile)
        }
        if let data = try? JSONEncoder().encode(notes) {
            try? data.write(to: notesFile)
        }
    }

    func saveSession(_ session: Session) {
        if let idx = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[idx] = session
        } else {
            sessions.insert(session, at: 0)
        }
        save()
    }

    func deleteSession(_ session: Session) {
        sessions.removeAll { $0.id == session.id }
        notes.removeAll { $0.sessionId == session.id }
        save()
    }

    func saveNote(_ note: Note) {
        if let idx = notes.firstIndex(where: { $0.id == note.id }) {
            notes[idx] = note
        } else {
            notes.append(note)
        }
        save()
    }

    func notes(for sessionId: UUID) -> [Note] {
        notes.filter { $0.sessionId == sessionId }
    }

    func sessionDirectory(for sessionId: UUID) -> URL {
        let dir = baseDir.appendingPathComponent("sessions/\(sessionId.uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
