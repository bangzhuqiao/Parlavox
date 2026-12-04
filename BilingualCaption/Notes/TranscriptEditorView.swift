import SwiftUI

// MARK: - 转写记录编辑器（段落可编辑）

struct TranscriptEditorView: View {
    let note: AppNote
    @ObservedObject var manager: NotesManager
    @StateObject private var editorState: TranscriptEditorState

    init(note: AppNote, manager: NotesManager) {
        self.note = note
        self.manager = manager
        _editorState = StateObject(wrappedValue: TranscriptEditorState(segments: note.segments))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(editorState.segments.indices, id: \.self) { i in
                    SegmentEditorRow(segment: $editorState.segments[i]) {
                        var updated = note
                        updated.segments = editorState.segments
                        manager.updateNote(updated)
                    }
                }
                Color.clear.frame(height: 20)
            }
            .padding(16)
        }
    }
}

final class TranscriptEditorState: ObservableObject {
    @Published var segments: [NoteSegment]
    init(segments: [NoteSegment]) { self.segments = segments }
}

struct SegmentEditorRow: View {
    @Binding var segment: NoteSegment
    let onSave: () -> Void
    @StateObject private var rowState: SegmentRowState

    init(segment: Binding<NoteSegment>, onSave: @escaping () -> Void) {
        _segment = segment
        self.onSave = onSave
        _rowState = StateObject(wrappedValue: SegmentRowState(
            original: segment.wrappedValue.originalText,
            translated: segment.wrappedValue.translatedText ?? ""
        ))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                Text(segment.speaker).font(.caption.bold()).foregroundColor(.accentColor)
                Text(segment.displayTimestamp).font(.caption2.monospaced()).foregroundColor(.secondary)
            }

            // 原文（可编辑）
            TextEditor(text: $rowState.originalText)
                .font(.body)
                .frame(minHeight: 36)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06)))
                .textSelection(.enabled)
                .onChange(of: rowState.originalText) { _, v in
                    segment.originalText = v
                    onSave()
                }

            // 译文（有内容时显示，可编辑）
            if segment.translatedText != nil || !rowState.translatedText.isEmpty {
                TextEditor(text: $rowState.translatedText)
                    .font(.body).foregroundColor(.secondary)
                    .frame(minHeight: 36)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.05)))
                    .textSelection(.enabled)
                    .onChange(of: rowState.translatedText) { _, v in
                        segment.translatedText = v.isEmpty ? nil : v
                        onSave()
                    }
            }
        }
    }
}

final class SegmentRowState: ObservableObject {
    @Published var originalText: String
    @Published var translatedText: String
    init(original: String, translated: String) {
        originalText = original
        translatedText = translated
    }
}
