import Foundation

actor TranslationQueue {
    private var queue: [TranscriptSegment] = []
    private let maxQueueSize = 3
    var isProcessing = false

    // 添加翻译任务（本地通道优先级更高）
    func enqueue(_ segment: TranscriptSegment) {
        // 队列满时移除最旧的远程通道任务
        if queue.count >= maxQueueSize {
            if let idx = queue.firstIndex(where: { $0.channel == .remote }) {
                queue.remove(at: idx)
            } else {
                queue.removeFirst()
            }
        }
        // 本地通道插队到远程通道前面
        if segment.channel == .local,
           let firstRemoteIdx = queue.firstIndex(where: { $0.channel == .remote }) {
            queue.insert(segment, at: firstRemoteIdx)
        } else {
            queue.append(segment)
        }
    }

    func dequeue() -> TranscriptSegment? {
        queue.isEmpty ? nil : queue.removeFirst()
    }

    func queueCount() -> Int { queue.count }
}
