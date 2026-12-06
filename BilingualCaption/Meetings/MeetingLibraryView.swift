// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import SwiftUI
import AppKit

// MARK: - 会议库主视图（两栏：分级树 / 会议详情）
//
// 会议是聚合根：转写、手记、总结、音频都在会议详情里。
// 分级树列合并了原来的「文件夹面板」和「会议列表」，参考系统「笔记」App 的分级样式。

final class MeetingLibraryViewState: ObservableObject {
    /// nil = 全部会议；NoteFolder.trashId = 垃圾箱；其余为文件夹 id
    static let uncategorizedId = UUID(uuidString: "00000000-0000-0000-0000-000000000098")!

    @Published var selectedFolderId: UUID? = nil
    @Published var selectedCustomerId: UUID? = nil
    @Published var selectedMeetingId: UUID? = nil   // 详情页始终跟随"最后点击的那场"
    @Published var showNewFolder = false
    @Published var showNewCustomer = false

    // 多选（B4）：selectedMeetingIds 驱动行高亮；selectionAnchor 用于 Shift 区间计算
    @Published var selectedMeetingIds: Set<UUID> = []
    var selectionAnchor: UUID? = nil   // 不驱动 UI，不用 @Published

    // 搜索跳转意图（显式下传；onAppear 消费后置 nil 保证重复触发）
    @Published var searchJumpTab: MeetingDetailState.Tab? = nil
    @Published var searchJumpSegmentIndex: Int? = nil

    // 批量永久删除确认（⑨）
    @Published var showBatchPermanentDeleteAlert = false
    var pendingPermanentDeleteIds: Set<UUID> = []
}

final class MeetingLibraryLayoutState: ObservableObject {
    @Published var listDraft: CGFloat? = nil
}

struct MeetingLibraryView: View {
    @ObservedObject private var library = MeetingLibrary.shared
    @StateObject private var state = MeetingLibraryViewState()
    @StateObject private var layout = MeetingLibraryLayoutState()

    @AppStorage("meetingLib.listWidth") private var listManualWidth: Double = 0

    private var displayListWidth: CGFloat {
        layout.listDraft ?? resolveColumnWidth(manual: CGFloat(listManualWidth), auto: 280)
    }

    var body: some View {
        HStack(spacing: 0) {
            MeetingListPanel(library: library, state: state)
                .frame(width: displayListWidth)

            ColumnDivider(
                onDrag: { delta in layout.listDraft = clampListWidth((layout.listDraft ?? displayListWidth) + delta) },
                onEnd:  { if let d = layout.listDraft { listManualWidth = Double(d); layout.listDraft = nil } },
                onDoubleClick: { listManualWidth = 0 }
            )

            MeetingDetailPanel(library: library, state: state)
                .frame(minWidth: 300, maxWidth: .infinity)
        }
        .sheet(isPresented: $state.showNewFolder) {
            LibraryNewFolderSheet(library: library, isPresented: $state.showNewFolder)
        }
        .sheet(isPresented: $state.showNewCustomer) {
            LibraryNewCustomerSheet(isPresented: $state.showNewCustomer)
        }
        .onChange(of: library.lastCreatedMeetingId) { _, newId in
            guard let newId else { return }
            state.selectedFolderId = nil
            state.selectedCustomerId = nil
            state.selectedMeetingId = newId
        }
    }
}

// MARK: - 列宽与组 key 纯函数（mirror 测试覆盖）

func resolveColumnWidth(manual: CGFloat, auto: CGFloat) -> CGFloat { manual > 0 ? manual : auto }
func clampListWidth(_ w: CGFloat) -> CGFloat { min(360, max(220, w)) }   // 分级树需更宽余量 [220,360]

/// 跨组复合行 id：groupKey + "|" + meetingId（防 LazyVStack 同 id 碰撞吞行）
func groupedRowId(groupKey: String, meetingId: UUID) -> String { groupKey + "|" + meetingId.uuidString }

private struct GroupedMeetingRow: Identifiable {
    let groupKey: String
    let meeting: Meeting
    var id: String { groupedRowId(groupKey: groupKey, meetingId: meeting.id) }
}

/// 组折叠状态序列化：逗号分隔字符串 ↔ Set<String>
func parseGroupKeys(_ raw: String) -> Set<String> {
    guard !raw.isEmpty else { return [] }
    return Set(raw.split(separator: ",").map(String.init))
}
func serializeGroupKeys(_ s: Set<String>) -> String { s.sorted().joined(separator: ",") }

/// B3 拖放 payload 解析（逗号分隔 UUID 字符串）
private func parseDragPayload(_ payload: [String]) -> [UUID] {
    payload.flatMap { $0.split(separator: ",") }
        .compactMap { UUID(uuidString: String($0).trimmingCharacters(in: .whitespaces)) }
}

private let customerEmerald = Color(red: 0.15, green: 0.50, blue: 0.38)


final class RenameState: ObservableObject {
    @Published var isRenaming = false
    @Published var text = ""
}




// MARK: - 列分隔条

final class ColumnDividerState: ObservableObject {
    @Published var prevTranslation: CGFloat = 0
}

struct ColumnDivider: View {
    var onDrag: (CGFloat) -> Void = { _ in }
    var onEnd: () -> Void = {}
    var onDoubleClick: () -> Void = {}
    var collapseHandle: (isCollapsed: Bool, action: () -> Void)? = nil

    @StateObject private var s = ColumnDividerState()

    var body: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.3))
            .frame(width: 1)
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
            .overlay {
                if let h = collapseHandle {
                    Button(action: h.action) {
                        Image(systemName: h.isCollapsed ? "chevron.right" : "chevron.left")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.secondary)
                            .frame(width: 14, height: 36)
                            .background(
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(Color(NSColor.controlBackgroundColor))
                                    .shadow(color: .black.opacity(0.12), radius: 2, x: 1, y: 0)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(h.isCollapsed ? "展开侧栏 ⌥⌘S" : "折叠侧栏 ⌥⌘S")
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { v in
                        let delta = v.translation.width - s.prevTranslation
                        s.prevTranslation = v.translation.width
                        onDrag(delta)
                    }
                    .onEnded { _ in s.prevTranslation = 0; onEnd() }
            )
            .onTapGesture(count: 2) { onDoubleClick() }
            .onHover { h in h ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
    }
}


// MARK: - 组头行

struct LibraryGroupHeaderRow: View {
    let icon: String
    let name: String
    let count: Int
    let color: Color
    let isExpanded: Bool
    let isSelected: Bool
    let onTap: () -> Void
    var folder: NoteFolder? = nil
    var customer: Customer? = nil
    var isTrashGroup: Bool = false
    @ObservedObject var library: MeetingLibrary
    @ObservedObject var state: MeetingLibraryViewState
    @ObservedObject var customerLibrary: CustomerLibrary
    var onEmptyTrash: (() -> Void)? = nil

    @StateObject private var renameState = RenameState()

    var body: some View {
        Group {
            if renameState.isRenaming {
                HStack(spacing: 8) {
                    Image(systemName: icon).foregroundColor(color).font(.caption).frame(width: 18)
                    TextField("", text: $renameState.text, onCommit: commitRename)
                        .textFieldStyle(.plain).font(.body)
                }
                .padding(.leading, 10).padding(.trailing, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7).fill(color.opacity(0.1)))
            } else {
                Button(action: onTap) {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.caption2).foregroundColor(.secondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 12)
                        Image(systemName: icon)
                            .foregroundColor(isSelected ? .white : color).frame(width: 18)
                        Text(name).font(.body)
                            .foregroundColor(isSelected ? .white : .primary).lineLimit(1)
                        Spacer()
                        if count > 0 {
                            Text("\(count)").font(.caption2)
                                .foregroundColor(isSelected ? .white.opacity(0.75) : .secondary)
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(isSelected ? color : Color.clear))
                }
                .buttonStyle(.plain)
                .contextMenu { contextMenuContent }
            }
        }
    }

    @ViewBuilder private var contextMenuContent: some View {
        if let folder = folder, !folder.isDefault {
            Button("重命名") { renameState.text = folder.name; renameState.isRenaming = true }
            Divider()
            Button("删除文件夹", role: .destructive) {
                library.deleteFolder(folder)
                if state.selectedFolderId == folder.id {
                    state.selectedFolderId = nil; state.selectedCustomerId = nil; state.selectedMeetingId = nil
                }
            }
        } else if let customer = customer {
            Button("重命名") { renameState.text = customer.name; renameState.isRenaming = true }
            Divider()
            Button("删除客户", role: .destructive) {
                customerLibrary.deleteCustomer(customer)
                if state.selectedCustomerId == customer.id {
                    state.selectedCustomerId = nil; state.selectedMeetingId = nil
                }
            }
        } else if isTrashGroup {
            Button("清空垃圾箱…", role: .destructive) { onEmptyTrash?() }
        }
    }

    private func commitRename() {
        let name = renameState.text.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { renameState.isRenaming = false; return }
        if let folder = folder { library.renameFolder(folder, to: name) }
        else if let customer = customer { customerLibrary.renameCustomer(customer, to: name) }
        renameState.isRenaming = false
    }
}

// MARK: - 列2：会议列表

final class MeetingListPanelState: ObservableObject {
    @Published var showEmptyTrashAlert = false
    @Published var searchQuery = ""
    @Published var searchResults: [SearchResultGroup] = []
    /// 防抖任务句柄：新按键取消上一次未执行的搜索，避免逐键全量扫描
    var searchTask: Task<Void, Never>? = nil
    var isSearchActive: Bool { !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

struct MeetingListPanel: View {
    @ObservedObject var library: MeetingLibrary
    @ObservedObject var state: MeetingLibraryViewState
    @ObservedObject private var customerLibrary = CustomerLibrary.shared
    @StateObject private var panelState = MeetingListPanelState()

    @AppStorage("meetingLib.collapsedGroups") private var collapsedGroupsRaw: String = ""

    // MARK: - 组展开状态

    private var collapsedGroups: Set<String> { parseGroupKeys(collapsedGroupsRaw) }

    private func toggleGroup(key: String) {
        var g = collapsedGroups
        if g.contains(key) { g.remove(key) } else { g.insert(key) }
        collapsedGroupsRaw = serializeGroupKeys(g)
    }

    private func isGroupSelected(key: String) -> Bool {
        switch key {
        case "all":   return state.selectedFolderId == nil && state.selectedCustomerId == nil
        case "uncat": return state.selectedFolderId == MeetingLibraryViewState.uncategorizedId
        case "trash": return state.selectedFolderId == NoteFolder.trashId
        default:
            if key.hasPrefix("cust:"),
               let uuidStr = key.split(separator: ":").last,
               let uuid = UUID(uuidString: String(uuidStr)) {
                return state.selectedCustomerId == uuid
            }
            return state.selectedFolderId == UUID(uuidString: key)
        }
    }

    private func selectGroup(key: String) {
        switch key {
        case "all":
            state.selectedFolderId = nil; state.selectedCustomerId = nil; state.selectedMeetingId = nil
        case "uncat":
            state.selectedFolderId = MeetingLibraryViewState.uncategorizedId
            state.selectedCustomerId = nil; state.selectedMeetingId = nil
        case "trash":
            state.selectedFolderId = NoteFolder.trashId
            state.selectedCustomerId = nil; state.selectedMeetingId = nil
        default:
            if key.hasPrefix("cust:"),
               let uuidStr = key.split(separator: ":").last,
               let uuid = UUID(uuidString: String(uuidStr)) {
                state.selectedCustomerId = uuid
                state.selectedFolderId = nil; state.selectedMeetingId = nil
            } else if let uuid = UUID(uuidString: key) {
                state.selectedFolderId = uuid
                state.selectedCustomerId = nil; state.selectedMeetingId = nil
            }
        }
    }

    // MARK: - 可见会议列表（⇧ 区间坐标空间）

    private var visibleMeetings: [Meeting] {
        var result: [Meeting] = []
        let g = collapsedGroups
        if !g.contains("all")   { result.append(contentsOf: library.activeMeetings) }
        if !g.contains("uncat") { result.append(contentsOf: library.meetings(inFolder: nil)) }
        for folder in library.folders.filter({ $0.parentId == nil }).sorted(by: { $0.sortOrder < $1.sortOrder }) {
            if !g.contains(folder.id.uuidString) { result.append(contentsOf: library.meetings(inFolder: folder.id)) }
        }
        if !g.contains("trash") { result.append(contentsOf: library.trashedMeetings) }
        for customer in customerLibrary.customers.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
            let key = "cust:" + customer.id.uuidString
            if !g.contains(key) { result.append(contentsOf: library.activeMeetings.filter { $0.customerId == customer.id }) }
        }
        return result
    }

    // MARK: - body

    var body: some View {
        panelContent
            .background(Color(.windowBackgroundColor))
            .focusable()
            .focusEffectDisabled(true)
            .onKeyPress(.escape) { state.selectedMeetingIds = []; state.selectionAnchor = nil; return .handled }
            .onKeyPress("a") {
                guard NSEvent.modifierFlags.contains(.command) else { return .ignored }
                state.selectedMeetingIds = Set(visibleMeetings.map(\.id)); return .handled
            }
            .onKeyPress(.delete) {
                // ⌫ 只软删非垃圾箱会议（⑨ 保留：垃圾箱永久删只走右键/清空 alert）
                let trashIds = Set(library.trashedMeetings.map(\.id))
                let toDelete = state.selectedMeetingIds.filter { !trashIds.contains($0) }
                batchSoftDelete(toDelete); return .handled
            }
            .onChange(of: library.meetings) { _, _ in reconcileSelection() }
            .onChange(of: state.selectedFolderId) { _, _ in clearSelection() }
            .onChange(of: state.selectedCustomerId) { _, _ in clearSelection() }  // G1
            .onChange(of: panelState.searchQuery) { _, q in if !q.isEmpty { clearSelection() } }
            .onAppear {
                // 垃圾箱默认折叠（key 从未写入时初始化）
                if UserDefaults.standard.object(forKey: "meetingLib.collapsedGroups") == nil {
                    collapsedGroupsRaw = "trash"
                }
            }
            .alert("清空垃圾箱", isPresented: $panelState.showEmptyTrashAlert) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) {
                    library.emptyTrash()
                    state.selectedMeetingId = nil; state.selectedMeetingIds = []; state.selectionAnchor = nil
                }
            } message: {
                Text("将永久删除垃圾箱中的 \(library.trashedMeetings.count) 场会议（含音频与转写），不可恢复。")
            }
            .alert("永久删除 \(state.pendingPermanentDeleteIds.count) 场会议？",
                   isPresented: $state.showBatchPermanentDeleteAlert) {
                Button("取消", role: .cancel) { state.pendingPermanentDeleteIds = [] }
                Button("永久删除", role: .destructive) {
                    state.pendingPermanentDeleteIds.forEach { library.permanentlyDeleteMeeting($0) }
                    state.pendingPermanentDeleteIds = []
                    state.selectedMeetingIds = []; state.selectionAnchor = nil; state.selectedMeetingId = nil
                }
            } message: { Text("此操作不可恢复（含音频与转写）。") }
    }

    // MARK: - 面板内容

    @ViewBuilder
    private var panelContent: some View {
        VStack(spacing: 0) {
            // 标题栏：会议库 + 新建按钮
            HStack {
                Text("会议库").font(.headline)
                Spacer()
                if panelState.isSearchActive {
                    Text("\(panelState.searchResults.count) 场").font(.caption2).foregroundColor(.secondary)
                }
                Button { state.showNewFolder = true } label: {
                    Image(systemName: "folder.badge.plus").foregroundColor(.secondary)
                }
                .buttonStyle(.plain).help("新建文件夹")
                Button { state.showNewCustomer = true } label: {
                    Image(systemName: "person.badge.plus").foregroundColor(.secondary)
                }
                .buttonStyle(.plain).help("新建客户")
            }
            .padding(.horizontal, 12).padding(.vertical, 10)

            // 搜索框
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary).font(.caption)
                TextField("搜索会议…", text: $panelState.searchQuery)
                    .textFieldStyle(.plain).font(.body)
                if panelState.isSearchActive {
                    Button { panelState.searchQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain).help("清除搜索")
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color(NSColor.controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 10).padding(.bottom, 6)
            .onChange(of: panelState.searchQuery) { _, query in
                panelState.searchTask?.cancel()
                panelState.searchTask = Task {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard !Task.isCancelled else { return }
                    await MainActor.run { panelState.searchResults = library.search(query: query) }
                }
            }

            Divider()

            // C1 分支顺序：全库空 → 搜索激活 → 分级树
            let fullLibraryEmpty = library.activeMeetings.isEmpty && library.trashedMeetings.isEmpty
            if fullLibraryEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "waveform.and.mic").font(.largeTitle).foregroundColor(.secondary)
                    Text("暂无会议").foregroundColor(.secondary)
                    Text("录音停止后会议自动出现在这里").font(.caption).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if panelState.isSearchActive {
                SearchResultsView(results: panelState.searchResults, query: panelState.searchQuery, state: state)
            } else {
                treeContent
            }
        }
    }

    // MARK: - 分级树

    @ViewBuilder
    private var treeContent: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                groupSection(key: "all", icon: "tray.full.fill", name: "全部会议",
                             color: .accentColor, meetings: library.activeMeetings, isTrashGroup: false)

                groupSection(key: "uncat", icon: "tray", name: "未分类",
                             color: .secondary, meetings: library.meetings(inFolder: nil), isTrashGroup: false,
                             dropAction: { parseDragPayload($0).forEach { library.moveMeeting($0, toFolder: nil) } })

                ForEach(library.folders.filter { $0.parentId == nil }.sorted { $0.sortOrder < $1.sortOrder }) { folder in
                    groupSection(key: folder.id.uuidString, icon: "folder", name: folder.name,
                                 color: .accentColor, meetings: library.meetings(inFolder: folder.id),
                                 isTrashGroup: false, folder: folder,
                                 dropAction: { parseDragPayload($0).forEach { library.moveMeeting($0, toFolder: folder.id) } })
                }

                groupSection(key: "trash", icon: "trash.fill", name: "垃圾箱",
                             color: library.trashedMeetings.isEmpty ? .secondary : .red,
                             meetings: library.trashedMeetings, isTrashGroup: true,
                             dropAction: { parseDragPayload($0).forEach { library.deleteMeeting($0) } })

                // C4：客户区头（caption 标签，无按钮——按钮已在标题栏）
                if !customerLibrary.customers.isEmpty {
                    Text("客户")
                        .font(.caption).foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 2)

                    ForEach(customerLibrary.customers.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { customer in
                        groupSection(key: "cust:" + customer.id.uuidString,
                                     icon: "person.fill", name: customer.name, color: customerEmerald,
                                     meetings: library.activeMeetings.filter { $0.customerId == customer.id },
                                     isTrashGroup: false, customer: customer)
                    }
                }
            }
            .padding(.vertical, 6).padding(.horizontal, 4)
        }
    }

    @ViewBuilder
    private func groupSection(
        key: String, icon: String, name: String, color: Color,
        meetings: [Meeting], isTrashGroup: Bool,
        folder: NoteFolder? = nil, customer: Customer? = nil,
        dropAction: (([String]) -> Void)? = nil
    ) -> some View {
        let isExpanded = !collapsedGroups.contains(key)

        LibraryGroupHeaderRow(
            icon: icon, name: name, count: meetings.count,
            color: color, isExpanded: isExpanded, isSelected: isGroupSelected(key: key),
            onTap: { selectGroup(key: key); toggleGroup(key: key) },
            folder: folder, customer: customer, isTrashGroup: isTrashGroup,
            library: library, state: state, customerLibrary: customerLibrary,
            onEmptyTrash: isTrashGroup ? { panelState.showEmptyTrashAlert = true } : nil
        )
        .dropDestination(for: String.self) { payload, _ in
            guard let action = dropAction else { return false }
            action(payload); state.selectedMeetingIds = []; state.selectionAnchor = nil; return true
        }

        if isExpanded {
            if meetings.isEmpty {
                Text("暂无会议")
                    .font(.caption).foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 30).padding(.vertical, 4)
            } else {
                ForEach(meetings.map { GroupedMeetingRow(groupKey: key, meeting: $0) }) { row in
                    MeetingRowButton(
                        meeting: row.meeting,
                        isSelected: state.selectedMeetingIds.contains(row.meeting.id),
                        isPrimary: state.selectedMeetingId == row.meeting.id,
                        isTrash: isTrashGroup,
                        library: library, state: state,
                        meetings: visibleMeetings
                    )
                    .padding(.leading, 18)
                }
            }
        }
    }

    // MARK: - 辅助

    private func batchSoftDelete(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        ids.forEach { library.deleteMeeting($0) }
        clearSelection()
    }

    private func clearSelection() {
        state.selectedMeetingIds = []
        state.selectionAnchor = nil
    }

    private func reconcileSelection() {
        let valid = state.selectedMeetingIds.filter { library.meeting(id: $0) != nil }
        state.selectedMeetingIds = valid
        if let sid = state.selectedMeetingId, library.meeting(id: sid) == nil {
            state.selectedMeetingId = nil
        }
    }
}

// MARK: - 搜索结果视图

struct SearchResultsView: View {
    let results: [SearchResultGroup]
    let query: String
    @ObservedObject var state: MeetingLibraryViewState

    var body: some View {
        if results.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 32)).foregroundColor(.secondary)
                Text("没有找到「\(query)」").foregroundColor(.secondary)
                Text("试试其他关键词，或检查拼写")
                    .font(.caption).foregroundColor(.secondary)
                Button("清除搜索") { state.selectedMeetingId = nil }
                    .buttonStyle(.borderedProminent).controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(results) { group in
                        // 会议标题行
                        Text(group.meeting.title)
                            .font(.caption.bold())
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)

                        // 命中行（≤3）
                        ForEach(group.hits) { hit in
                            SearchHitRow(hit: hit, query: query) {
                                state.selectedMeetingId = hit.meeting.id
                                state.searchJumpTab = hit.field.tab
                                state.searchJumpSegmentIndex = hit.segmentIndex
                            }
                        }

                        // "还有 N 条"折叠行
                        if group.totalCount > group.hits.count {
                            Text("还有 \(group.totalCount - group.hits.count) 条命中")
                                .font(.caption2).foregroundColor(.secondary)
                                .padding(.horizontal, 16).padding(.bottom, 4)
                        }

                        Divider().padding(.horizontal, 8)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }
}

struct SearchHitRow: View {
    let hit: SearchHit
    let query: String
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: 8) {
                // 字段徽章
                Text(hit.field.rawValue)
                    .font(.caption2).bold()
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Capsule().fill(hit.field.labelColor.opacity(0.15)))
                    .foregroundColor(hit.field.labelColor)
                    .frame(minWidth: 32)

                // 高亮片段
                highlightedSnippet
                    .font(.caption)
                    .foregroundColor(.primary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color.secondary.opacity(0.0001))  // 扩大点击区域
        .cornerRadius(6)
        .padding(.horizontal, 4)
    }

    private var highlightedSnippet: Text {
        let s = hit.snippet
        let hl = hit.highlightRange
        guard hl.lowerBound < s.endIndex, hl.upperBound <= s.endIndex else {
            return Text(s)
        }
        let before = String(s[s.startIndex..<hl.lowerBound])
        let match  = String(s[hl])
        let after  = String(s[hl.upperBound...])
        return Text(before) + Text(match).bold().foregroundColor(hit.field.labelColor) + Text(after)
    }
}

typealias MeetingRowState = RenameState

struct MeetingRowButton: View {
    let meeting: Meeting
    var isSelected: Bool = false     // 在选中集内
    var isPrimary: Bool = false      // 是详情页主选中（更深色）
    let isTrash: Bool
    @ObservedObject var library: MeetingLibrary
    @ObservedObject var state: MeetingLibraryViewState
    let meetings: [Meeting]          // 当前列表（Shift 区间计算用）
    @StateObject private var rowState = MeetingRowState()
    @ObservedObject private var customerLibrary = CustomerLibrary.shared

    // B4：点击时读 modifier flags 决定选择语义
    private func handleTap() {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift), let anchor = state.selectionAnchor,
           let aIdx = meetings.firstIndex(where: { $0.id == anchor }),
           let cIdx = meetings.firstIndex(where: { $0.id == meeting.id }) {
            let lo = min(aIdx, cIdx); let hi = max(aIdx, cIdx)
            state.selectedMeetingIds = Set(meetings[lo...hi].map(\.id))
            state.selectedMeetingId = meeting.id    // C3
        } else if flags.contains(.command) {
            if state.selectedMeetingIds.contains(meeting.id) {
                state.selectedMeetingIds.remove(meeting.id)
            } else {
                state.selectedMeetingIds.insert(meeting.id)
                state.selectedMeetingId = meeting.id
            }
            state.selectionAnchor = meeting.id
        } else {
            state.selectedMeetingIds = [meeting.id]
            state.selectionAnchor = meeting.id
            state.selectedMeetingId = meeting.id
        }
    }

    // B3+C2：右键行的操作目标集
    private var contextTargetIds: Set<UUID> {
        state.selectedMeetingIds.contains(meeting.id) ? state.selectedMeetingIds : [meeting.id]
    }

    var body: some View {
        Button(action: handleTap) {
            VStack(alignment: .leading, spacing: 3) {
                if rowState.isRenaming {
                    TextField("", text: $rowState.text, onCommit: commitRename)
                        .textFieldStyle(.plain).font(.body.weight(.semibold))
                        .foregroundColor(isSelected ? .white : .primary)
                } else {
                    Text(meeting.title)
                        .font(.body).fontWeight(isSelected ? .semibold : .regular)
                        .foregroundColor(isSelected ? .white : .primary).lineLimit(1)
                }
                HStack(spacing: 4) {
                    Text(meeting.date, style: .date)
                    if meeting.durationSeconds > 0 {
                        Text("·"); Text("\(meeting.durationSeconds / 60)分")
                    }
                    if meeting.hasTranscript {
                        Text("·"); Text("\(meeting.segmentCount) 段")
                    }
                }
                .font(.caption2).foregroundColor(isSelected ? .white.opacity(0.75) : .secondary)

                // 资产徽章：这场会议里有什么一目了然
                HStack(spacing: 6) {
                    if meeting.hasAudio {
                        Image(systemName: "waveform")
                    }
                    if meeting.hasSummary {
                        Image(systemName: "sparkles")
                    }
                    if meeting.hasUserNote {
                        Image(systemName: "note.text")
                    }
                    if meeting.hasTranscript && !meeting.speakerCalibrated {
                        Text("待回填")
                            .font(.caption2)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Capsule().fill(Color.orange.opacity(0.15)))
                            .foregroundColor(.orange)
                    }
                    if meeting.hasCorrected {
                        Text("已校正")
                            .font(.caption2)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Capsule().fill(Color.green.opacity(0.15)))
                            .foregroundColor(.green)
                    }
                    // ⑧：只读 marksCount 冗余字段，不去读 marks.json
                    if meeting.marksCount > 0 {
                        Text("⚑ \(meeting.marksCount)")
                            .font(.caption2)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Capsule().fill(markAmber.opacity(0.15)))
                            .foregroundColor(markAmber)
                    }
                    if let cid = meeting.customerId,
                       let customerName = customerLibrary.customers.first(where: { $0.id == cid })?.name {
                        Text(customerName)
                            .font(.caption2)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Capsule().fill(customerEmerald.opacity(0.15)))
                            .foregroundColor(customerEmerald)
                    }
                }
                .font(.caption2)
                .foregroundColor(isSelected ? .white.opacity(0.65) : .secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7).fill(
                isPrimary ? Color.accentColor : (isSelected ? Color.accentColor.opacity(0.35) : Color.clear)
            ))
        }
        .buttonStyle(.plain)
        // B3 拖放：draggable 挂在 label 容器上（直接挂 Button 时 macOS 有时不触发）
        .draggable(makeDragPayload())
        .contextMenu {
            let targets = contextTargetIds
            let n = targets.count
            if isTrash {
                if n > 1 {
                    Button("恢复（\(n) 场）") { targets.forEach { library.restoreMeeting($0) }; clear() }
                    Divider()
                    // ⑨：批量永久删除弹确认
                    Button("永久删除（\(n) 场）…", role: .destructive) {
                        state.pendingPermanentDeleteIds = targets
                        state.showBatchPermanentDeleteAlert = true
                    }
                } else {
                    Button("恢复") { library.restoreMeeting(meeting.id) }
                    Divider()
                    // ⑨：单条永久删除也路由进同一个 alert（历史遗漏，补齐）
                    Button("永久删除…", role: .destructive) {
                        state.pendingPermanentDeleteIds = [meeting.id]
                        state.showBatchPermanentDeleteAlert = true
                    }
                }
            } else {
                if n == 1 {
                    Button("重命名") { rowState.text = meeting.title; rowState.isRenaming = true }
                    Button("导出 Markdown") { library.exportMeeting(meeting) }
                    Divider()
                }
                // B3+C2 右键「移动到」
                let moveLabel = n > 1 ? "移动 \(n) 场会议到" : "移动到"
                Menu(moveLabel) {
                    Button("未分类") { targets.forEach { library.moveMeeting($0, toFolder: nil) }; clear() }
                    Divider()
                    ForEach(library.folders) { folder in
                        Button(folder.name) { targets.forEach { library.moveMeeting($0, toFolder: folder.id) }; clear() }
                    }
                }
                .disabled(library.folders.isEmpty)
                Divider()
                let deleteLabel = n > 1 ? "移入垃圾箱（\(n) 场）" : "移入垃圾箱"
                Button(deleteLabel, role: .destructive) {
                    targets.forEach { library.deleteMeeting($0) }; clear()
                }
            }
        }
    }

    private func makeDragPayload() -> String {
        let ids = state.selectedMeetingIds.contains(meeting.id)
            ? state.selectedMeetingIds : [meeting.id]
        return ids.map(\.uuidString).joined(separator: ",")
    }

    private func clear() { state.selectedMeetingIds = []; state.selectionAnchor = nil }   // C4

    private func commitRename() {
        library.renameMeeting(meeting.id, to: rowState.text)
        rowState.isRenaming = false
    }
}


// MARK: - 列3：会议详情（转写 / 校正版 / 手记 / 总结 / 音频 五 Tab）
//
// 信息架构：主 Tab = 不同数据产物；「逐段/按发言人」= 转写 Tab 内的显示模式，
// 降级为迷你控件与主 Tab 同行右对齐——一行控件，主从分明。
// 校正版是独立产物（corrected.json），不属于"显示模式"，故提升为主 Tab。

final class MeetingDetailState: ObservableObject {
    enum Tab: String, CaseIterable {
        case transcript = "转写"
        case corrected  = "校正版"
        case note       = "手记"
        case summary    = "总结"
        case audio      = "音频"
    }
    enum TranscriptViewMode: String, CaseIterable {
        case segments  = "逐段"
        case bySpeaker = "按发言人"
    }
    @Published var activeTab: Tab = .transcript
    @Published var transcriptViewMode: TranscriptViewMode = .segments
    @Published var title = ""
    @Published var noteBody = ""
    @Published var noteDirty = false
    @Published var copied = false
    @Published var showSpeakerKitNotReady = false
    /// 搜索跳转目标段索引，编辑器滚动消费后经 onJumpHandled 回调置 nil
    @Published var pendingJumpIndex: Int? = nil
    /// 跳转代次：重复点击同一段索引时 onChange 对同值不触发，用自增代次保证每次必触发
    @Published var jumpNonce: Int = 0
}

struct MeetingDetailPanel: View {
    @ObservedObject var library: MeetingLibrary
    @ObservedObject var state: MeetingLibraryViewState
    @ObservedObject private var customerLibrary = CustomerLibrary.shared  // C2：客户改名即时刷新

    var selectedMeeting: Meeting? {
        guard let id = state.selectedMeetingId else { return nil }
        return library.meeting(id: id)
    }

    var body: some View {
        Group {
            if let meeting = selectedMeeting {
                MeetingDetailView(
                    meeting: meeting, library: library,
                    jumpTab: state.searchJumpTab,
                    jumpSegmentIndex: state.searchJumpSegmentIndex
                ) {
                    state.searchJumpTab = nil
                    state.searchJumpSegmentIndex = nil
                }
                .id(meeting.id)
            } else if let cid = state.selectedCustomerId,
                      let customer = customerLibrary.customers.first(where: { $0.id == cid }) {
                CustomerInsightView(customer: customer, library: library)
                    .id(cid)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "waveform.and.mic").font(.system(size: 48)).foregroundColor(.secondary)
                    Text("选择一场会议").font(.title3).foregroundColor(.secondary)
                    Text("转写、手记、总结、音频都在这里").font(.caption).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(.textBackgroundColor))
    }
}

// MARK: - 客户洞察页

final class CustomerInsightViewState: ObservableObject {
    @Published var summariesByMeeting: [UUID: [String: String]] = [:]
    @Published var hotwordDraft: String = ""   // 热词编辑草稿
    var hotwordDebounce: Task<Void, Never>? = nil
}

struct CustomerInsightView: View {
    let customer: Customer
    @ObservedObject var library: MeetingLibrary
    @ObservedObject private var customerLibrary = CustomerLibrary.shared  // C2：insights 变化即时刷新
    @ObservedObject private var generator = SummaryGenerator.shared
    @ObservedObject private var settings = InsightSettings.shared
    @EnvironmentObject private var asrManager: ASREngineManager
    @StateObject private var viewState = CustomerInsightViewState()

    private let amber = Color(red: 0.78, green: 0.52, blue: 0.12)
    private let emerald = Color(red: 0.15, green: 0.50, blue: 0.38)

    private var customerMeetings: [Meeting] {
        library.meetings.filter { $0.customerId == customer.id && !$0.isDeleted }
    }
    private var totalMinutes: Int { customerMeetings.reduce(0) { $0 + $1.durationSeconds } / 60 }
    private var mostRecentDate: Date? { customerMeetings.map(\.date).max() }

    private var currentSignature: String {
        let base = customerInsightSignature(meetings: customerMeetings, summariesByMeeting: viewState.summariesByMeeting)
        return insightFullSignature(base: base, templateBody: settings.activeTemplate.body)
    }
    private var cachedInsight: CustomerInsight? { customerLibrary.insights[customer.id] }
    private var signatureStale: Bool {
        guard let c = cachedInsight else { return false }
        return c.signature != currentSignature
    }

    private var isGenerating: Bool { generator.generatingCustomerId == customer.id }
    private var isRecording: Bool { asrManager.currentMeetingId != nil }
    private var canGenerate: Bool { generator.ollamaAvailable && !isRecording && !isGenerating }
    private var hasSummaries: Bool { viewState.summariesByMeeting.values.contains { !$0.isEmpty } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // 页头
                HStack(spacing: 12) {
                    Image(systemName: "person.fill")
                        .font(.title2).foregroundColor(emerald)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(customer.name).font(.title3).bold()
                        let dateFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()
                        Text("\(customerMeetings.count) 场会议 · 总时长 \(totalMinutes) 分钟" +
                             (mostRecentDate.map { " · 最近 " + dateFmt.string(from: $0) } ?? ""))
                            .font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                }
                .padding(.bottom, 4)

                Divider()

                // 热词编辑卡
                VStack(alignment: .leading, spacing: 8) {
                    Text("客户热词").font(.headline)
                    Text("本场客户录音时，这些词会加入识别偏置（逗号/顿号/换行分隔，建议 ≤ 20 个）")
                        .font(.caption).foregroundColor(.secondary)
                    ZStack(alignment: .topLeading) {
                        Text(viewState.hotwordDraft.isEmpty ? " " : viewState.hotwordDraft)
                            .font(.body).foregroundColor(.clear)
                            .padding(.horizontal, 5).padding(.vertical, 8)
                        TextEditor(text: $viewState.hotwordDraft)
                            .font(.body).scrollContentBackground(.hidden)
                            .onChange(of: viewState.hotwordDraft) { _, newVal in
                                viewState.hotwordDebounce?.cancel()
                                viewState.hotwordDebounce = Task {
                                    try? await Task.sleep(nanoseconds: 500_000_000)
                                    guard !Task.isCancelled else { return }
                                    await MainActor.run {
                                        customerLibrary.updateHotwords(customer,
                                            to: parseHotwordInput(newVal))
                                    }
                                }
                            }
                    }
                    .frame(minHeight: 60)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06)))
                    let count = parseHotwordInput(viewState.hotwordDraft).count
                    Text("\(count) 个词").font(.caption2).foregroundColor(.secondary)
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.06)))
                .onChange(of: customer.id) { _, _ in resetHotwordDraft() }

                // 洞察卡
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("客户洞察").font(.headline)
                        Spacer()
                        Picker("", selection: $settings.activeTemplateId) {
                            ForEach(settings.templates) { tpl in
                                Text(tpl.name).tag(tpl.id.uuidString)
                            }
                        }
                        .frame(width: 120).labelsHidden()
                        refreshButton
                    }

                    if isGenerating {
                        HStack(spacing: 8) {
                            ProgressView().scaleEffect(0.8)
                            Text("正在聚合 \(customerMeetings.count) 场会议总结…")
                                .font(.caption).foregroundColor(.secondary)
                        }
                    } else if let insight = cachedInsight {
                        if signatureStale {
                            Label("会议或总结已更新，建议刷新", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption).foregroundColor(amber)
                        }
                        Text(insight.content)
                            .font(.body).textSelection(.enabled)
                        let genFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f }()
                        Text("基于 \(customerMeetings.count) 场会议 · 生成于 \(genFmt.string(from: insight.generatedAt))")
                            .font(.caption2).foregroundColor(.secondary)
                    } else if !hasSummaries {
                        Text("该客户还没有可聚合的会议总结。请先在各场会议中生成总结，再点「生成洞察」。")
                            .font(.caption).foregroundColor(.secondary)
                    }

                    if let err = generator.errorMessages[customer.id] {
                        Text(err).font(.caption).foregroundColor(Color(red: 0.68, green: 0.14, blue: 0.26))
                    }
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.06)))
            }
            .padding(20)
        }
        .onAppear { loadSummaries(); resetHotwordDraft() }
    }

    @ViewBuilder private var refreshButton: some View {
        let label = cachedInsight == nil ? "生成洞察" : "刷新"
        Button {
            Task { await generator.generateCustomerInsight(customer: customer, isRecording: isRecording) }
        } label: {
            Label(label, systemImage: "arrow.clockwise")
        }
        .buttonStyle(.borderedProminent).controlSize(.small)
        .disabled(!canGenerate)
        .help(isRecording ? "录音结束后再生成" : (!generator.ollamaAvailable ? "Ollama 未运行" : ""))
    }

    private func resetHotwordDraft() {
        viewState.hotwordDraft = customer.hotwords.joined(separator: "，")
    }

    private func loadSummaries() {
        var dict: [UUID: [String: String]] = [:]
        for m in customerMeetings {
            dict[m.id] = library.loadSummaries(meetingId: m.id)
        }
        viewState.summariesByMeeting = dict
    }
}

// MARK: - UX-5b 纯函数

/// A-1: NoteSegment → TranscriptSegment，end 取下一段 start；末段兜底 +2000ms。
/// 同时被 tabSRTText（转写+校正版）和 tabExportFile（校正版导出）两处调用（③确认）。
func noteSegsToTranscriptSegs(_ segs: [NoteSegment]) -> [TranscriptSegment] {
    segs.enumerated().map { i, seg in
        let nextStart = i + 1 < segs.count ? segs[i + 1].timestampMs : Int64.min
        let end: Int64 = nextStart > seg.timestampMs ? nextStart : seg.timestampMs + 2000
        return TranscriptSegment(channel: .local, type: .final,
                                 absoluteStartMs: seg.timestampMs, absoluteEndMs: end,
                                 originalText: seg.originalText, translatedText: seg.translatedText,
                                 speakerLabel: seg.speaker, asrEngine: "meeting")
    }
}

/// C-6: Tab 是否需要显示灰点（有 tab 但内容未生成）
func tabNeedsDot(tab: MeetingDetailState.Tab, meeting: Meeting) -> Bool {
    switch tab {
    case .corrected: return !meeting.hasCorrected
    case .summary:   return !meeting.hasSummary
    default:         return false
    }
}

// MARK: - UX-5 Tab 级复制/导出纯函数（mirror 测试覆盖）

/// 给定 tab 返回可复制文本（nil = 无内容或不支持复制）
@MainActor
func tabCopyText(tab: MeetingDetailState.Tab, meeting: Meeting, library: MeetingLibrary) -> String? {
    switch tab {
    case .transcript:
        guard meeting.hasTranscript else { return nil }
        return library.loadTranscript(meetingId: meeting.id)
            .filter { !$0.originalText.isEmpty }
            .map { s in
                var line = s.originalText
                if let t = s.translatedText, !t.isEmpty { line += "\n\(t)" }
                return line
            }.joined(separator: "\n\n")
    case .corrected:
        guard meeting.hasCorrected else { return nil }
        return library.loadCorrected(meetingId: meeting.id)
            .filter { !$0.originalText.isEmpty }
            .map { seg in
                var line = seg.originalText
                if let t = seg.translatedText, !t.isEmpty { line += "\n\(t)" }
                return line
            }.joined(separator: "\n\n")
    case .note:
        let note = library.loadUserNote(meetingId: meeting.id)
        return note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : note
    case .summary:
        guard meeting.hasSummary else { return nil }
        let summaries = library.loadSummaries(meetingId: meeting.id)
        guard !summaries.isEmpty else { return nil }
        return summaries.sorted { $0.key < $1.key }
            .map { "## \($0.key)\n\($0.value)" }.joined(separator: "\n\n")
    case .audio:
        return nil
    }
}

/// 给定 tab 返回 SRT 文本（nil = 不支持 SRT 或无内容）
@MainActor
func tabSRTText(tab: MeetingDetailState.Tab, meeting: Meeting, library: MeetingLibrary) -> String? {
    let segments: [NoteSegment]
    switch tab {
    case .transcript:
        guard meeting.hasTranscript else { return nil }
        segments = library.loadTranscript(meetingId: meeting.id)
    case .corrected:
        guard meeting.hasCorrected else { return nil }
        segments = library.loadCorrected(meetingId: meeting.id)
    default: return nil
    }
    return ExportManager.exportSRT(segments: noteSegsToTranscriptSegs(segments))
}

/// 禁用原因文案（nil = 可用）
func tabDisableReason(tab: MeetingDetailState.Tab, meeting: Meeting) -> String? {
    switch tab {
    case .transcript:  return meeting.hasTranscript ? nil : "暂无转写内容"
    case .corrected:   return meeting.hasCorrected  ? nil : "尚未完成离线校正"
    case .note:        return nil   // 空手记时 tabCopyText 返回 nil 自然禁用
    case .summary:     return meeting.hasSummary    ? nil : "总结尚未生成"
    case .audio:       return meeting.hasAudio      ? nil : "音频文件不存在"
    }
}

struct MeetingDetailView: View {
    let meeting: Meeting
    @ObservedObject var library: MeetingLibrary
    var jumpTab: MeetingDetailState.Tab? = nil        // C1: 显式下传
    var jumpSegmentIndex: Int? = nil                   // C1: 显式下传
    var onJumpConsumed: (() -> Void)? = nil            // C2: 消费后回调置 nil
    @EnvironmentObject private var asrManager: ASREngineManager
    @StateObject private var s = MeetingDetailState()
    @ObservedObject private var customerLibrary = CustomerLibrary.shared

    var sourceLabel: String {
        switch meeting.source {
        case MeetingSource.recording:     return "实时录音"
        case MeetingSource.recovery:      return "崩溃恢复"
        case MeetingSource.file:          return "文件转写"
        case MeetingSource.importedAudio: return "仅录音"
        default:                          return "迁移数据"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // C-4: 标题行 + 状态 chips（右对齐）
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                TextField("标题", text: $s.title, onCommit: commitTitle)
                    .font(.title2.bold()).textFieldStyle(.plain)

                Spacer()

                // D-1: 待校准→待回填（声纹语境）；C-4: 状态 chips 移到标题行右侧
                if meeting.hasTranscript && !meeting.speakerCalibrated {
                    Text("待回填")
                        .font(.caption2)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Color.orange.opacity(0.15)))
                        .foregroundColor(.orange)
                        .help("说话人标签来自停顿启发式；声纹回填后自动转为真实分人")
                    if meeting.hasAudio {
                        // F-2: 终态优先（inProgress 置 false 与 failed/completed 同一瞬间，必须先判终态）
                        if asrManager.diarizationRetryInProgress {
                            ProgressView().controlSize(.small).scaleEffect(0.7)
                            Text("回填中…").font(.caption2)
                        } else if asrManager.diarizationFailed {
                            Text("回填失败").font(.caption2).foregroundColor(.orange)
                            Button("重试") {
                                if let path = library.audioPathForDiarizationRetry(meetingId: meeting.id) {
                                    asrManager.retryDiarization(forMeeting: meeting.id, audioPath: path)
                                }
                            }.font(.caption2).buttonStyle(.bordered).controlSize(.mini)
                        } else if asrManager.diarizationCompleted {
                            Text("✓ 回填完成").font(.caption2).foregroundColor(.green)
                        } else {
                            Button("重试回填") {
                                guard SpeakerKitService.shared.isReady else {
                                    SpeakerKitService.shared.prepare()
                                    s.showSpeakerKitNotReady = true
                                    return
                                }
                                if let path = library.audioPathForDiarizationRetry(meetingId: meeting.id) {
                                    asrManager.retryDiarization(forMeeting: meeting.id, audioPath: path)
                                }
                            }
                            .font(.caption2).buttonStyle(.bordered).controlSize(.mini)
                            .help("重新运行声纹分离，更新说话人标签")
                        }
                    } else {
                        Button("不再提示") { library.dismissCalibrationBadge(meetingId: meeting.id) }
                            .font(.caption2).buttonStyle(.bordered).controlSize(.mini)
                            .help("此会议无音频，无法运行声纹回填，手动消除提示")
                    }
                }
                // AUD-1: ② 绑会议 ID，只在对应详情页显示，不全局飘
                if asrManager.audioArchiveFailedMeetingId == meeting.id {
                    Text("音频归档失败").font(.caption2).foregroundColor(.red)
                    Button("重试") { asrManager.retryAudioArchive() }
                        .font(.caption2).buttonStyle(.bordered).controlSize(.mini)
                        .help("重新将录音文件归档进会议 bundle")
                }
                if meeting.isDeleted {
                    Image(systemName: "trash").foregroundColor(.red).font(.caption2)
                    Text("已删除").font(.caption2).foregroundColor(.red)
                }
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 2)

            // C-4: 元数据行仅静态信息（无状态混排）
            HStack(spacing: 8) {
                Image(systemName: "calendar").foregroundColor(.secondary)
                Text(meeting.date.formatted(date: .abbreviated, time: .shortened))
                if meeting.durationSeconds > 0 {
                    Text("·")
                    Image(systemName: "clock").foregroundColor(.secondary)
                    Text("\(meeting.durationSeconds / 60)分\(meeting.durationSeconds % 60)秒")
                }
                Text("·")
                Text(sourceLabel)
            }
            .font(.caption2).foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.bottom, 10)

            // C-6: Tab 行（含灰点状态标记）+ C-2 拆分复制/导出 + C-7 视觉收尾
            HStack(spacing: 8) {
                // C-6: Tab picker 圆点用 Text+ 拼接（F-1 修复：HStack 会被 segmented Picker 拆平导致选项错乱）
                Picker("", selection: $s.activeTab) {
                    ForEach(MeetingDetailState.Tab.allCases, id: \.self) { tab in
                        (Text(tab.rawValue) + (tabNeedsDot(tab: tab, meeting: meeting)
                            ? Text(" ●").font(.system(size: 7)).foregroundColor(.secondary.opacity(0.6))
                            : Text("")))
                        .tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)

                Spacer()

                // C-2: 复制图标按钮（独立，不含导出项）
                Button {
                    if let text = tabCopyText(tab: s.activeTab, meeting: meeting, library: library) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        s.copied = true
                        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); s.copied = false }
                    }
                } label: {
                    Image(systemName: s.copied ? "checkmark.circle.fill" : "doc.on.doc")
                        .foregroundColor(s.copied ? .green : nil)
                }
                .buttonStyle(.plain)
                .disabled(tabCopyText(tab: s.activeTab, meeting: meeting, library: library) == nil)  // F-4: 音频 Tab 也正确 disable
                .help("复制当前标签页 ⌘⇧C")
                .background(
                    Button("") {
                        if let text = tabCopyText(tab: s.activeTab, meeting: meeting, library: library) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            s.copied = true
                            Task { try? await Task.sleep(nanoseconds: 1_500_000_000); s.copied = false }
                        }
                    }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .opacity(0)
                )

                // C-2: 导出 Menu（⌘E 退化为快速 .md 导出；SwiftUI Menu 无 isPresented，声明退化方案）
                tabExportOnlyMenu
            }
            .padding(.horizontal, 20).padding(.bottom, 10)

            Divider()

            // C-1: 视图模式下沉到内容区顶部（仅转写/校正版，不占 Tab 行）
            if s.activeTab == .transcript || s.activeTab == .corrected {
                HStack {
                    Text("视图").font(.caption2).foregroundColor(.secondary)
                    Picker("", selection: $s.transcriptViewMode) {
                        ForEach(MeetingDetailState.TranscriptViewMode.allCases, id: \.self) {
                            Text($0.rawValue).tag($0)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 140)
                    .help("「逐段」原始分段；「按发言人」连续同一说话人合并显示（不改数据）")
                    Spacer()
                }
                .padding(.horizontal, 20).padding(.vertical, 6)
                Divider()
            }

            switch s.activeTab {
            case .transcript:
                MeetingTranscriptEditorView(meeting: meeting, library: library,
                                           viewMode: s.transcriptViewMode,
                                           jumpToIndex: s.pendingJumpIndex,
                                           jumpNonce: s.jumpNonce,
                                           onJumpHandled: { s.pendingJumpIndex = nil })
                    // 回填成功后校正标志翻转 → 重建编辑器
                    .id(meeting.speakerCalibrated)
            case .corrected:
                MeetingCorrectedView(meeting: meeting, library: library,
                                    jumpToIndex: s.pendingJumpIndex,
                                    jumpNonce: s.jumpNonce,
                                    onJumpHandled: { s.pendingJumpIndex = nil })
            case .note:
                noteTab
            case .summary:
                MeetingSummaryTab(meeting: meeting, library: library)
            case .audio:
                MeetingAudioTab(meeting: meeting, library: library)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                // 复制/导出已迁至选项卡行右侧（UX-5），此处只保留会议级操作
                // C-3: 会议级操作收进 ⋯ 菜单（带文字，消除谜之图标）；位置保留 toolbar（macOS 惯例，通报声明偏差）
                Menu {
                    if !library.folders.isEmpty {
                        Menu {
                            Button("移动到「未分类」") { library.moveMeeting(meeting.id, toFolder: nil) }
                            Divider()
                            ForEach(library.folders.filter { $0.id != meeting.folderId }) { folder in
                                Button("移动到「\(folder.name)」") { library.moveMeeting(meeting.id, toFolder: folder.id) }
                            }
                        } label: { Label("移动到文件夹", systemImage: "folder") }
                    }
                    if !customerLibrary.customers.isEmpty {
                        Menu {
                            Button("解除关联") { library.assignCustomer(meeting.id, to: nil) }
                            Divider()
                            ForEach(customerLibrary.customers.filter { $0.id != meeting.customerId }) { c in
                                Button("关联「\(c.name)」") { library.assignCustomer(meeting.id, to: c.id) }
                            }
                        } label: { Label("关联客户", systemImage: "person") }
                    }
                } label: { Label("更多操作", systemImage: "ellipsis.circle") }

            }
        }
        .onAppear {
            s.title = meeting.title
            s.noteBody = library.loadUserNote(meetingId: meeting.id)
            s.noteDirty = false
            // C2: 跨会议跳转时视图经 .id 重建，在 onAppear 消费（onChange 对新建视图初始值不触发）
            if jumpTab != nil {
                consumeJumpIntent()
            } else {
                s.activeTab = meeting.hasTranscript ? .transcript : (meeting.hasUserNote ? .note : .transcript)
            }
        }
        // 同会议内点击搜索命中：视图不重建、onAppear 不触发，必须在此消费（修复同会议/同 Tab 跳转无效）
        .onChange(of: jumpTab) { _, _ in consumeJumpIntent() }
        .onDisappear { saveNoteIfNeeded() }
        .alert("SpeakerKit 未就绪", isPresented: $s.showSpeakerKitNotReady) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("声纹模型正在加载，就绪后请再点一次「重试回填」。可在设置页查看加载状态。")
        }
    }

    /// 消费搜索跳转意图：切 Tab + 记录目标段 + 代次自增（同段重复点击也能再触发），最后回调置 nil。
    /// 跳转一律落到「逐段」模式：滚动锚点与原始段索引一致，「按发言人」合并视图下索引空间不同。
    // MARK: - UX-5b Tab 级导出 Menu（C-2 拆分：复制独立按钮，此处只含导出项）

    @ViewBuilder private var tabExportOnlyMenu: some View {
        let copyText = tabCopyText(tab: s.activeTab, meeting: meeting, library: library)
        let reason   = tabDisableReason(tab: s.activeTab, meeting: meeting)

        // C-5: .menuStyle(.borderlessButton) 消除蓝色 chevron 视觉事故
        Menu {
            switch s.activeTab {
            case .transcript, .corrected:
                if copyText != nil {
                    Button("导出 Markdown (.md)") { tabExportFile(format: .markdown) }
                    Button("导出字幕 (.srt)") { tabExportFile(format: .srt) }
                } else {
                    Button("导出（\(reason ?? "无内容")）") {}.disabled(true)
                }
            case .note:
                if let text = copyText {
                    Button("导出手记 (.md)") { tabSaveText(text, name: "\(meeting.title)-手记.md") }
                } else {
                    Button("导出（手记为空）") {}.disabled(true)
                }
            case .summary:
                if let text = copyText {
                    Button("导出总结 (.md)") { tabSaveText(text, name: "\(meeting.title)-总结.md") }
                } else {
                    Button("导出（\(reason ?? "总结未生成")）") {}.disabled(true)
                }
            case .audio:
                Button("导出音频文件（.wav）") {
                    NSWorkspace.shared.activateFileViewerSelecting([library.audioURL(meeting)])
                }
                .disabled(!meeting.hasAudio)
                if let r = reason { Button("（\(r)）") {}.disabled(true) }
            }
        } label: {
            Label("导出", systemImage: "square.and.arrow.up")
        }
        .menuStyle(.borderlessButton)   // C-5: 消除蓝色 chevron
        .fixedSize()
        // B-2: ⌘E 退化方案（SwiftUI Menu 无 isPresented；⌘E = 快速 .md/srt 导出；通报声明）
        .background(
            Button("") { tabExportFile(format: .markdown) }
                .keyboardShortcut("e", modifiers: [.command])
                .opacity(0)
        )
    }

    private func tabExportFile(format: MeetingLibrary.MeetingExportFormat) {
        switch s.activeTab {
        case .transcript:
            library.exportMeeting(meeting, format: format)
        case .corrected:
            // A-1: 使用 noteSegsToTranscriptSegs，end 取下一段 start（③两处接线确认）
            let segs = noteSegsToTranscriptSegs(library.loadCorrected(meetingId: meeting.id))
            let content: String
            switch format {
            case .markdown: content = tabCopyText(tab: .corrected, meeting: meeting, library: library) ?? ""
            case .srt:      content = ExportManager.exportSRT(segments: segs)
            case .csv:      content = ExportManager.exportCSV(segments: segs)
            }
            tabSaveText(content, name: "\(meeting.title)-校正版.\(format.rawValue)")
        default: break
        }
    }

    private func tabSaveText(_ content: String, name: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            try? content.write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.open(url)
        }
    }

    private func consumeJumpIntent() {
        guard let tab = jumpTab else { return }
        s.activeTab = tab
        if tab == .transcript { s.transcriptViewMode = .segments }
        s.pendingJumpIndex = jumpSegmentIndex
        s.jumpNonce += 1
        onJumpConsumed?()   // 置 nil，保证同会议重复点击可再触发
    }

    // 手记 Tab：纯文本 Markdown，自动保存
    private var noteTab: some View {
        ZStack(alignment: .topLeading) {
            if s.noteBody.isEmpty {
                Text("记录这场会议的要点、待办、想法…")
                    .foregroundColor(Color.secondary.opacity(0.6)).font(.body)
                    .padding(.horizontal, 20).padding(.top, 14).allowsHitTesting(false)
            }
            TextEditor(text: $s.noteBody)
                .font(.body)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .scrollContentBackground(.hidden).background(Color.clear)
                .onChange(of: s.noteBody) { _, _ in
                    s.noteDirty = true
                    saveNoteIfNeeded()
                }
        }
    }

    private func commitTitle() {
        library.renameMeeting(meeting.id, to: s.title)
    }

    private func saveNoteIfNeeded() {
        guard s.noteDirty else { return }
        library.saveUserNoteDebounced(meetingId: meeting.id, text: s.noteBody)
        s.noteDirty = false
    }
}

// MARK: - 总结 Tab（生成工作台：选类型 → 生成 → 自动落盘到本会议）
//
// 原独立「AI 总结」导航页的能力全部收编到这里：Ollama 状态、5 种类型、生成、
// 结果展示与保存。总结是会议的视图，不是独立笔记实体——生成即写入 summary.json。

final class MeetingSummaryTabState: ObservableObject {
    @Published var selectedType: SummaryType = .minutes
}

struct MeetingSummaryTab: View {
    let meeting: Meeting
    @ObservedObject var library: MeetingLibrary
    @ObservedObject private var generator = SummaryGenerator.shared
    @StateObject private var tabState = MeetingSummaryTabState()
    @StateObject private var cardState = SpeakerAnalysisCardState()

    var isGenerating: Bool { generator.generatingId == meeting.id }
    var error: String? { generator.errorMessages[meeting.id] }
    var hasContent: Bool { meeting.hasTranscript && meeting.segmentCount > 0 }

    var body: some View {
        VStack(spacing: 0) {
            // ── 控制条 ──
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(generator.ollamaAvailable ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(generator.ollamaAvailable ? "Ollama 已连接" : "Ollama 未运行")
                        .font(.caption2)
                        .foregroundColor(generator.ollamaAvailable ? .green : .orange)
                    Spacer()
                    Button("刷新") { Task { await generator.checkOllama() } }
                        .font(.caption2).buttonStyle(.plain).foregroundColor(.accentColor)
                }

                // 6 种总结类型
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(SummaryType.allCases, id: \.self) { type in
                            Button(action: { tabState.selectedType = type }) {
                                Label(type.rawValue, systemImage: type.icon)
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(tabState.selectedType == type ? .accentColor : nil)
                            .background(
                                tabState.selectedType == type
                                    ? RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.1))
                                    : nil
                            )
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        Task { await generator.generate(meeting: meeting, type: tabState.selectedType) }
                    } label: {
                        if isGenerating {
                            Label("生成中…", systemImage: "arrow.clockwise")
                        } else {
                            Label("生成「\(tabState.selectedType.rawValue)」", systemImage: "sparkles")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!generator.ollamaAvailable || isGenerating || !hasContent)

                    if !generator.ollamaAvailable {
                        Text("需要 Ollama 运行（ollama serve）")
                            .font(.caption2).foregroundColor(.orange)
                    } else if !hasContent {
                        Text("此会议没有转写内容，无法总结")
                            .font(.caption2).foregroundColor(.orange)
                    } else {
                        Text("生成后自动保存到本会议")
                            .font(.caption2).foregroundColor(.secondary)
                    }
                    Spacer()
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color.secondary.opacity(0.04))

            Divider()

            // ── 内容区：已保存的总结（含刚生成的） ──
            let summaries = library.loadSummaries(meetingId: meeting.id)
            ScrollView {
                // C2：发言分析卡片置于 ScrollView 内顶部，四分支之前；零模型纯统计
                if hasContent {
                    SpeakerAnalysisCard(meeting: meeting, library: library, state: cardState)
                        .padding(.horizontal, 16).padding(.top, 12)
                        .onAppear { cardState.recompute(meeting: meeting, library: library) }
                        // C1：Meeting.== 只比较 id，监听三个具体字段触发重算
                        .onChange(of: meeting.speakerCalibrated) { _, _ in
                            cardState.recompute(meeting: meeting, library: library)
                        }
                        .onChange(of: meeting.speakerNames) { _, _ in
                            cardState.recompute(meeting: meeting, library: library)
                        }
                        .onChange(of: meeting.segmentCount) { _, _ in
                            cardState.recompute(meeting: meeting, library: library)
                        }
                    Divider().padding(.horizontal, 16).padding(.top, 8)
                }
                if let err = error {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                        Text(err).foregroundColor(.secondary)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if isGenerating {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在生成「\(tabState.selectedType.rawValue)」…").foregroundColor(.secondary)
                        Text("基于 \(OllamaSettingsManager.shared.selectedModel) 分析 \(meeting.segmentCount) 段转写内容")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                } else if summaries.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "sparkles").font(.system(size: 36)).foregroundColor(.secondary)
                        Text("还没有总结").foregroundColor(.secondary)
                        Text("在上方选择类型，点击「生成」")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(summaries.sorted(by: { $0.key < $1.key }), id: \.key) { type, content in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(type).font(.headline)
                                    Spacer()
                                    Button {
                                        tabState.selectedType = SummaryType(rawValue: type) ?? .minutes
                                        Task { await generator.generate(meeting: meeting, type: tabState.selectedType) }
                                    } label: {
                                        Label("重新生成", systemImage: "arrow.clockwise")
                                    }
                                    .buttonStyle(.bordered).controlSize(.small)
                                    .disabled(isGenerating || !generator.ollamaAvailable)
                                    Button {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(content, forType: .string)
                                    } label: {
                                        Label("复制", systemImage: "doc.on.doc")
                                    }
                                    .buttonStyle(.bordered).controlSize(.small)
                                }
                                Text(content)
                                    .font(.body)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.06)))
                        }
                    }
                    .padding(16)
                }
            }
        }
        .task { await generator.checkOllama() }
    }
}

// MARK: - 说话人重命名组件

/// popover 弹窗状态（收敛进 ObservableObject，避免 @State macro plugin 问题）
final class SpeakerRenameButtonState: ObservableObject {
    @Published var showPopover = false
    @Published var nameInput = ""
}

/// 可点击的说话人标签，点击弹 popover 重命名。
/// 录音中的会议禁用点击（isRecording 由外层传入）。
struct SpeakerRenameButton: View {
    let raw: String                      // 原始标签（meeting.speakerNames 的 key）
    let meeting: Meeting
    @ObservedObject var library: MeetingLibrary
    var isRecording: Bool = false
    var font: Font = .caption.bold()
    var foregroundColor: Color = .secondary
    @StateObject private var ps = SpeakerRenameButtonState()

    var displayName: String { meeting.displaySpeaker(raw) }

    var body: some View {
        Button {
            ps.nameInput = displayName
            ps.showPopover = true
        } label: {
            Text(displayName).font(font).foregroundColor(foregroundColor)
        }
        .buttonStyle(.plain)
        .disabled(isRecording)
        .help(isRecording ? "录音结束后再重命名" : "点击重命名说话人")
        .popover(isPresented: $ps.showPopover) {
            SpeakerRenamePopover(
                raw: raw, allRaws: [raw],
                meeting: meeting, library: library,
                nameInput: $ps.nameInput, isPresented: $ps.showPopover
            )
        }
    }
}

/// 按发言人视图专用：一个显示名下可对应多个原始标签（C1）
struct SpeakerRenameButtonMulti: View {
    let displayName: String              // 当前显示名（已映射）
    let raws: [String]                   // 该显示名对应的全部原始标签
    let meeting: Meeting
    @ObservedObject var library: MeetingLibrary
    var isRecording: Bool = false
    @StateObject private var ps = SpeakerRenameButtonState()

    var body: some View {
        Button {
            ps.nameInput = displayName
            ps.showPopover = true
        } label: {
            Text(displayName).font(.caption.bold()).foregroundColor(.secondary)
        }
        .buttonStyle(.plain)
        .disabled(isRecording)
        .help(isRecording ? "录音结束后再重命名" : "点击重命名说话人")
        .popover(isPresented: $ps.showPopover) {
            SpeakerRenamePopover(
                raw: raws.first ?? displayName, allRaws: raws,
                meeting: meeting, library: library,
                nameInput: $ps.nameInput, isPresented: $ps.showPopover
            )
        }
    }
}

struct SpeakerRenamePopover: View {
    let raw: String           // 代表原始标签（文案用）
    let allRaws: [String]     // 确认/恢复时循环操作的全部 raw（C1）
    let meeting: Meeting
    @ObservedObject var library: MeetingLibrary
    @Binding var nameInput: String
    @Binding var isPresented: Bool

    private var hasMapping: Bool { meeting.speakerNames[raw] != nil }
    private var trimmed: String { nameInput.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("原始标签：\(raw)").font(.caption2).foregroundColor(.secondary)
            if allRaws.count > 1 {
                Text("将重命名本会议中所有「\(raw)」等 \(allRaws.count) 个原始标签")
                    .font(.caption2).foregroundColor(.secondary)
            } else {
                Text("将重命名本会议中所有「\(raw)」")
                    .font(.caption2).foregroundColor(.secondary)
            }
            TextField("输入真实姓名", text: $nameInput)
                .textFieldStyle(.roundedBorder).frame(width: 200)
            HStack(spacing: 8) {
                Button("取消", role: .cancel) { isPresented = false }
                if hasMapping {
                    Button("恢复默认", role: .destructive) {
                        // C1：循环清除所有原始标签的映射
                        for r in allRaws { library.clearSpeakerName(meetingId: meeting.id, raw: r) }
                        isPresented = false
                    }
                }
                Spacer()
                Button("确定") {
                    // C1：循环写入所有原始标签的映射
                    for r in allRaws { library.renameSpeaker(meetingId: meeting.id, from: r, to: trimmed) }
                    isPresented = false
                }
                .disabled(trimmed.isEmpty)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16).frame(minWidth: 240)
    }
}

// MARK: - 发言分析卡片

final class SpeakerAnalysisCardState: ObservableObject {
    @Published var stats: [SpeakerStat] = []
    @Published var isApproximate: Bool = true

    @MainActor
    func recompute(meeting: Meeting, library: MeetingLibrary) {
        let turns    = library.loadSpeakerTurns(meetingId: meeting.id)
        let segments = library.loadTranscript(meetingId: meeting.id)
        let (s, approx) = computeSpeakerStats(
            turns: turns, segments: segments,
            meetingDurationSeconds: meeting.durationSeconds,
            displayName: meeting.displaySpeaker
        )
        stats = s; isApproximate = approx
    }
}

struct SpeakerAnalysisCard: View {
    let meeting: Meeting
    @ObservedObject var library: MeetingLibrary
    @ObservedObject var state: SpeakerAnalysisCardState

    private var longestStat: SpeakerStat? { state.stats.max(by: { $0.longestMonologueSeconds < $1.longestMonologueSeconds }) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 标题行 + 徽章（R3）
            HStack {
                Text("发言分析").font(.headline)
                Spacer()
                if state.isApproximate {
                    Text("按段落估算")
                        .font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                        .overlay(Capsule().stroke(Color.orange, lineWidth: 1))
                        .foregroundColor(.orange)
                        .help("未做声纹回填，时长按段落间隔估算；有音频的会议可执行「重试声纹回填」获得精确值")
                } else {
                    Text("按声纹时间")
                        .font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                        .overlay(Capsule().stroke(Color.green, lineWidth: 1))
                        .foregroundColor(.green)
                        .help("时长基于声纹分离的时间区间；若分人有误，可在转写页把同一人的多个标签改名为同一名字，统计自动合并")
                }
            }

            // 洞察行
            if let top = longestStat, top.longestMonologueSeconds > 0 {
                Text("💬 \(top.speaker) 最长连续发言 \(formatDuration(top.longestMonologueSeconds))")
                    .font(.caption).foregroundColor(.secondary)
            }

            // 每人行
            ForEach(state.stats, id: \.speaker) { stat in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle().fill(Color.speaker(for: stat.speaker)).frame(width: 8, height: 8)
                        Text(stat.speaker).font(.callout.bold())
                        Spacer()
                        Text("\(Int((stat.share * 100).rounded()))% · \(formatDuration(stat.totalSeconds))")
                            .font(.caption.monospacedDigit()).foregroundColor(.secondary)
                    }
                    // 占比条
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.12))
                                .frame(height: 4)
                            RoundedRectangle(cornerRadius: 3).fill(Color.speaker(for: stat.speaker))
                                .frame(width: geo.size.width * stat.share, height: 4)
                        }
                    }
                    .frame(height: 4)
                    // 副行
                    Text("\(stat.turnCount) 轮 · 最长独白 \(formatDuration(stat.longestMonologueSeconds)) · 提问 \(stat.questionCount) 次")
                        .font(.caption2).foregroundColor(.secondary)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.06)))
    }
}

// MARK: - 标记行

private let markAmber = Color(red: 0.78, green: 0.52, blue: 0.12)

final class MarkRowState: ObservableObject {
    @Published var showPopover = false
    @Published var noteInput = ""
    @Published var showDeleteConfirm = false  // popover 内二次确认（红线⑨）
}

struct MarkRow: View {
    let mark: Mark
    let meeting: Meeting
    @ObservedObject var library: MeetingLibrary
    @StateObject private var ps = MarkRowState()

    var body: some View {
        Button {
            ps.noteInput = mark.note
            ps.showDeleteConfirm = false
            ps.showPopover = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "flag.fill").foregroundColor(markAmber).font(.caption2)
                Text(mark.displayTimestamp)
                    .font(.caption2.monospaced()).foregroundColor(markAmber)
                Text(mark.note.isEmpty ? "点击补充速记…" : mark.note)
                    .font(.caption)
                    .foregroundStyle(mark.note.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(markAmber.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $ps.showPopover) {
            VStack(alignment: .leading, spacing: 10) {
                Text("⚑ \(mark.displayTimestamp)").font(.caption.bold()).foregroundColor(markAmber)
                if ps.showDeleteConfirm {
                    // 红线⑨：popover 内二次确认态
                    Text("确认删除这个标记？").font(.caption2).foregroundColor(.red)
                    HStack {
                        Button("取消") { ps.showDeleteConfirm = false }
                        Spacer()
                        Button("确认删除", role: .destructive) {
                            library.deleteMark(meetingId: meeting.id, markId: mark.id)
                            ps.showPopover = false
                        }
                    }
                } else {
                    TextField("补充速记…", text: $ps.noteInput)
                        .textFieldStyle(.roundedBorder).frame(width: 200)
                        .onSubmit {
                            library.updateMarkNote(meetingId: meeting.id, markId: mark.id, note: ps.noteInput)
                            ps.showPopover = false
                        }
                    HStack {
                        Button("删除标记", role: .destructive) { ps.showDeleteConfirm = true }
                        Spacer()
                        Button("保存") {
                            library.updateMarkNote(meetingId: meeting.id, markId: mark.id, note: ps.noteInput)
                            ps.showPopover = false
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(ps.noteInput == mark.note)
                    }
                }
            }
            .padding(14).frame(minWidth: 230)
        }
    }
}

// MARK: - 音频 Tab

struct MeetingAudioTab: View {
    let meeting: Meeting
    @ObservedObject var library: MeetingLibrary

    var body: some View {
        if meeting.hasAudio {
            let url = library.audioURL(meeting)
            VStack(spacing: 16) {
                Image(systemName: "waveform.circle").font(.system(size: 48)).foregroundColor(.accentColor)
                Text(url.lastPathComponent).font(.headline)
                Text(url.path).font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                HStack(spacing: 12) {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label("播放", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } label: {
                        Label("在 Finder 中显示", systemImage: "folder")
                    }
                    .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "waveform.slash").font(.system(size: 36)).foregroundColor(.secondary)
                Text("这场会议没有音频").foregroundColor(.secondary)
                Text("可能来自纯笔记迁移，或录音文件已被清理")
                    .font(.caption).foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - 转写编辑器（移植自旧 TranscriptEditorView，落盘点改为会议 bundle）

struct MeetingTranscriptEditorView: View {
    let meeting: Meeting
    @ObservedObject var library: MeetingLibrary
    var viewMode: MeetingDetailState.TranscriptViewMode = .segments
    var jumpToIndex: Int? = nil        // C1 下传的搜索跳转目标段索引
    var jumpNonce: Int = 0             // 跳转代次：值变化即触发滚动（同段重复点击也能再跳）
    var onJumpHandled: (() -> Void)? = nil   // 滚动消费后回调，置 nil 防切 Tab 回来重复跳
    @EnvironmentObject private var asrManager: ASREngineManager
    @StateObject private var editorState: MeetingTranscriptEditorState

    init(meeting: Meeting, library: MeetingLibrary,
         viewMode: MeetingDetailState.TranscriptViewMode = .segments,
         jumpToIndex: Int? = nil,
         jumpNonce: Int = 0,
         onJumpHandled: (() -> Void)? = nil) {
        self.meeting = meeting
        self.library = library
        self.viewMode = viewMode
        self.jumpToIndex = jumpToIndex
        self.jumpNonce = jumpNonce
        self.onJumpHandled = onJumpHandled
        _editorState = StateObject(wrappedValue: MeetingTranscriptEditorState(
            segments: MeetingLibrary.shared.loadTranscript(meetingId: meeting.id)))
    }

    /// 搜索跳转：滚动到命中段并短暂高亮。仅「逐段」模式的锚点与原始段索引一致，
    /// 详情层消费意图时已把 transcriptViewMode 切回 .segments。
    private func performJump(_ proxy: ScrollViewProxy) {
        guard let idx = jumpToIndex, editorState.segments.indices.contains(idx) else { return }
        onJumpHandled?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            withAnimation { proxy.scrollTo(idx, anchor: .center) }
            editorState.highlightedIndex = idx
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await MainActor.run { editorState.highlightedIndex = nil }
            }
        }
    }

    // C3: 按发言人模式 — 先映射显示名再单次合并，不写盘
    private var bySpeakerBlocks: [NoteSegment] {
        editorState.segments.map { seg -> NoteSegment in
            var s = seg; s.speaker = meeting.displaySpeaker(seg.speaker); return s
        }.mergedBySpeaker()
    }

    // C1: 显示名 → 全部原始标签（一对多映射，供 SpeakerRenameButtonMulti 使用）
    private var displayToRaws: [String: [String]] {
        var d: [String: [String]] = [:]
        for seg in editorState.segments {
            let disp = meeting.displaySpeaker(seg.speaker)
            if !d[disp, default: []].contains(seg.speaker) {
                d[disp, default: []].append(seg.speaker)
            }
        }
        return d
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            if editorState.segments.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "text.alignleft").font(.system(size: 36)).foregroundColor(.secondary)
                    Text("没有转写内容").foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
            } else if viewMode == .bySpeaker {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(bySpeakerBlocks.enumerated()), id: \.offset) { _, seg in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                // C1: 传入该显示名对应的全部原始标签
                                SpeakerRenameButtonMulti(
                                    displayName: seg.speaker,
                                    raws: displayToRaws[seg.speaker] ?? [seg.speaker],
                                    meeting: meeting, library: library,
                                    isRecording: asrManager.currentMeetingId == meeting.id
                                )
                                Text(seg.displayTimestamp).font(.caption2).foregroundStyle(.tertiary)
                            }
                            Text(seg.originalText).font(.body)
                            if let t = seg.translatedText, !t.isEmpty {
                                Text(t).font(.body).foregroundColor(.secondary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
                    }
                    Color.clear.frame(height: 20)
                }
                .padding(16)
            } else {
                // 逐段视图：标记行内联在转写流里（interleaveMarks 纯函数，单测覆盖）
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(interleaveMarks(segments: editorState.segments, marks: editorState.marks)) { item in
                        switch item {
                        case .segment(let i, _):
                            MeetingSegmentEditorRow(
                                segment: $editorState.segments[i],
                                onSave: { library.saveTranscriptDebounced(meetingId: meeting.id, segments: editorState.segments) },
                                meeting: meeting, library: library,
                                isRecording: asrManager.currentMeetingId == meeting.id
                            )
                            .id(i)   // 搜索跳转锚点：保持原始下标，不受标记插入影响
                            .background(
                                editorState.highlightedIndex == i
                                    ? RoundedRectangle(cornerRadius: 8).fill(Color.yellow.opacity(0.25))
                                    : nil
                            )
                            .animation(.easeOut(duration: 0.3), value: editorState.highlightedIndex)
                        case .mark(let mark):
                            MarkRow(mark: mark, meeting: meeting, library: library)
                                .id(mark.id)
                        }
                    }
                    Color.clear.frame(height: 20)
                }
                .padding(16)
            }
        }
        .onAppear {
            performJump(proxy)
            editorState.marks = library.loadMarks(meetingId: meeting.id)
        }
        // 视图已存在时的再次跳转（同会议/同 Tab）：onAppear 不触发，靠代次变化驱动
        .onChange(of: jumpNonce) { _, _ in performJump(proxy) }
        // 打点写入后 marksRevision 变化 → 刷新标记列表
        .onChange(of: library.marksRevision) { _, _ in
            editorState.marks = library.loadMarks(meetingId: meeting.id)
        }
        } // ScrollViewReader
    }
}

// MARK: - 校正版 Tab（corrected.json 只读展示 + 生成入口）

/// 校正版是独立数据产物（大模型重转写+声纹分人），与转写原料分离存放。
/// 原挂在转写 Tab 的显示模式里——概念错位且造成两排分段控件，现独立为第 5 个主 Tab。
struct MeetingCorrectedView: View {
    let meeting: Meeting
    @ObservedObject var library: MeetingLibrary
    var jumpToIndex: Int? = nil        // C4: 搜索跳转目标段索引
    var jumpNonce: Int = 0             // 跳转代次：值变化即触发滚动（同段重复点击也能再跳）
    var onJumpHandled: (() -> Void)? = nil   // 滚动消费后回调，置 nil 防切 Tab 回来重复跳
    @EnvironmentObject private var asrManager: ASREngineManager
    @StateObject private var s = MeetingCorrectedViewState()

    /// 搜索跳转：滚动到命中段并短暂高亮，消费后回调置 nil
    private func performJump(_ proxy: ScrollViewProxy) {
        guard let idx = jumpToIndex, let segs = s.segments, segs.indices.contains(idx) else { return }
        onJumpHandled?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            withAnimation { proxy.scrollTo(idx, anchor: .center) }
            s.highlightedIndex = idx
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await MainActor.run { s.highlightedIndex = nil }
            }
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            if let segs = s.segments, !segs.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("离线校正版 · 大模型重转写 + 声纹分人")
                        .font(.caption).foregroundColor(.secondary)
                    Spacer()
                    CorrectionButton(meeting: meeting, compact: true)
                }
                ForEach(Array(segs.enumerated()), id: \.offset) { i, seg in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            // 出口③：校正版说话人标签
                            SpeakerRenameButton(
                                raw: seg.speaker, meeting: meeting, library: library,
                                isRecording: asrManager.currentMeetingId == meeting.id
                            )
                            Text(seg.displayTimestamp).font(.caption2).foregroundStyle(.tertiary)
                        }
                        Text(seg.originalText).font(.body)
                        if let t = seg.translatedText, !t.isEmpty {
                            Text(t).font(.body).foregroundColor(.secondary)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(
                        s.highlightedIndex == i ? Color.yellow.opacity(0.25) : Color.secondary.opacity(0.06)
                    ))
                    .animation(.easeOut(duration: 0.3), value: s.highlightedIndex)
                    .id(i)   // C4: 搜索跳转锚点
                }
                Color.clear.frame(height: 20)
            }
            .padding(16)
        } else {
            // 尚未生成：说明 + 生成入口
            VStack(spacing: 12) {
                Image(systemName: "waveform.badge.magnifyingglass")
                    .font(.system(size: 36)).foregroundColor(.secondary)
                if meeting.hasAudio {
                    Text("用更大的模型重新识别本场录音，生成高质量校正版")
                        .foregroundColor(.secondary)
                    Text("原始转写保留不动；校正版含声纹分人，按需手动生成")
                        .font(.caption).foregroundColor(.secondary)
                    CorrectionButton(meeting: meeting, compact: false)
                } else {
                    Text("此会议无音频，无法离线校正").foregroundColor(.secondary)
                    Text("文件转写等无音频来源的会议没有校正原料")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 60)
            }
        }
        .onAppear {
            reloadCorrected()
            performJump(proxy)
        }
        // 视图已存在时的再次跳转（同会议/同 Tab）：onAppear 不触发，靠代次变化驱动
        .onChange(of: jumpNonce) { _, _ in performJump(proxy) }
        .onChange(of: meeting.hasCorrected) { _, _ in reloadCorrected() }
        } // ScrollViewReader
    }

    private func reloadCorrected() {
        s.segments = library.loadCorrected(meetingId: meeting.id)
    }
}

final class MeetingCorrectedViewState: ObservableObject {
    @Published var segments: [NoteSegment]?
    @Published var highlightedIndex: Int? = nil   // C4: 搜索命中高亮
}

/// 离线校正生成按钮（含进行中进度与错误提示）。
/// 独立组件：空状态和已生成页的「重新生成」共用。
struct CorrectionButton: View {
    let meeting: Meeting
    var compact: Bool = false
    @ObservedObject private var service = OfflineCorrectionService.shared

    private var isWorking: Bool { service.workingMeetingId == meeting.id }

    var body: some View {
        if isWorking {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(service.stageText).font(.caption)
                    ProgressView(value: service.progress).frame(width: compact ? 120 : 200)
                }
            }
        } else {
            VStack(alignment: compact ? .trailing : .center, spacing: 4) {
                Button {
                    Task { await service.generateCorrected(for: meeting) }
                } label: {
                    Label(compact ? "重新生成" : "生成离线校正版",
                          systemImage: "waveform.badge.magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(compact ? .mini : .regular)
                .disabled(service.workingMeetingId != nil)
                .help("使用 \(service.bestAvailableModelDisplayName) 模型重转写，含声纹分人；原始转写不动")
                if let err = service.errorMessage {
                    Text(err).font(.caption).foregroundColor(.red)
                }
            }
        }
    }
}

final class MeetingTranscriptEditorState: ObservableObject {
    @Published var segments: [NoteSegment]
    @Published var highlightedIndex: Int? = nil   // 搜索命中高亮（1.5s 渐出）
    @Published var marks: [Mark] = []             // 打点列表，onChange(marksRevision) 刷新
    init(segments: [NoteSegment]) { self.segments = segments }
}

struct MeetingSegmentEditorRow: View {
    @Binding var segment: NoteSegment
    let onSave: () -> Void
    // C2: 透传参数，驱动 SpeakerRenameButton
    let meeting: Meeting
    @ObservedObject var library: MeetingLibrary
    var isRecording: Bool = false
    @StateObject private var rowState: MeetingSegmentRowState

    init(segment: Binding<NoteSegment>, onSave: @escaping () -> Void,
         meeting: Meeting, library: MeetingLibrary, isRecording: Bool = false) {
        _segment = segment
        self.onSave = onSave
        self.meeting = meeting
        self.library = library
        self.isRecording = isRecording
        _rowState = StateObject(wrappedValue: MeetingSegmentRowState(
            original: segment.wrappedValue.originalText,
            translated: segment.wrappedValue.translatedText ?? ""
        ))
    }

    @FocusState private var focusedField: MeetingSegmentRowState.EditingField?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                // 出口①：逐段行说话人标签
                SpeakerRenameButton(
                    raw: segment.speaker, meeting: meeting, library: library,
                    isRecording: isRecording,
                    font: .caption.bold(), foregroundColor: .accentColor
                )
                Text(segment.displayTimestamp).font(.caption2.monospaced()).foregroundColor(.secondary)
            }

            // 原文：展示态 or 编辑态（不共存 TextEditor 与 Text，彻底消除滑轨）
            if rowState.editing == .original {
                TextEditor(text: $rowState.originalText)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.never)
                    .scrollDisabled(true)
                    .focused($focusedField, equals: .original)
                    .onExitCommand { commitAndExit() }
                    .frame(minHeight: 36)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.10)))
                    .onChange(of: rowState.originalText) { _, v in
                        segment.originalText = v; onSave()
                    }
            } else {
                Text(rowState.originalText.isEmpty ? "点按输入原文" : rowState.originalText)
                    .font(.body)
                    .foregroundColor(rowState.originalText.isEmpty ? .secondary.opacity(0.5) : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06)))
                    .contentShape(Rectangle())
                    .onTapGesture { rowState.editing = .original; focusedField = .original }
                    .textSelection(.enabled)
            }

            // 译文：展示态 or 编辑态
            if segment.translatedText != nil || !rowState.translatedText.isEmpty {
                if rowState.editing == .translated {
                    TextEditor(text: $rowState.translatedText)
                        .font(.body).foregroundColor(.secondary)
                        .scrollContentBackground(.hidden)
                        .scrollIndicators(.never)
                        .scrollDisabled(true)
                        .focused($focusedField, equals: .translated)
                        .onExitCommand { commitAndExit() }
                        .frame(minHeight: 36)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.08)))
                        .onChange(of: rowState.translatedText) { _, v in
                            segment.translatedText = v.isEmpty ? nil : v; onSave()
                        }
                } else {
                    Text(rowState.translatedText.isEmpty ? "点按输入译文" : rowState.translatedText)
                        .font(.body)
                        .foregroundColor(rowState.translatedText.isEmpty ? .secondary.opacity(0.5) : .secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.05)))
                        .contentShape(Rectangle())
                        .onTapGesture { rowState.editing = .translated; focusedField = .translated }
                        .textSelection(.enabled)
                }
            }
        }
        // 失焦时退出编辑并保存
        .onChange(of: focusedField) { _, newField in
            if newField == nil && rowState.editing != nil { commitAndExit() }
        }
    }

    private func commitAndExit() {
        segment.originalText = rowState.originalText
        if !rowState.translatedText.isEmpty { segment.translatedText = rowState.translatedText }
        onSave()
        rowState.editing = nil
        focusedField = nil
    }
}

final class MeetingSegmentRowState: ObservableObject {
    enum EditingField: Hashable { case original, translated }
    @Published var originalText: String
    @Published var translatedText: String
    @Published var editing: EditingField? = nil   // nil = 展示态
    init(original: String, translated: String) {
        originalText = original
        translatedText = translated
    }
}

// MARK: - 新建文件夹

final class LibraryNewFolderInputState: ObservableObject { @Published var name = "" }

struct LibraryNewFolderSheet: View {
    @ObservedObject var library: MeetingLibrary
    @Binding var isPresented: Bool
    @StateObject private var input = LibraryNewFolderInputState()

    var body: some View {
        VStack(spacing: 20) {
            Text("新建文件夹").font(.headline)
            TextField("文件夹名称", text: $input.name).textFieldStyle(.roundedBorder).onSubmit { create() }
            HStack(spacing: 12) {
                Button("取消") { isPresented = false }.keyboardShortcut(.cancelAction)
                Button("创建", action: create).buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(input.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24).frame(width: 300)
    }

    private func create() {
        let name = input.name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        _ = library.createFolder(name: name)
        isPresented = false
    }
}

// MARK: - 新建客户

final class LibraryNewCustomerInputState: ObservableObject { @Published var name = "" }

struct LibraryNewCustomerSheet: View {
    @Binding var isPresented: Bool
    @StateObject private var input = LibraryNewCustomerInputState()
    @ObservedObject private var customerLibrary = CustomerLibrary.shared

    var body: some View {
        VStack(spacing: 20) {
            Text("新建客户").font(.headline)
            TextField("客户名称", text: $input.name).textFieldStyle(.roundedBorder).onSubmit { create() }
            HStack(spacing: 12) {
                Button("取消") { isPresented = false }.keyboardShortcut(.cancelAction)
                Button("创建", action: create).buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(input.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24).frame(width: 300)
    }

    private func create() {
        let name = input.name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        customerLibrary.addCustomer(name: name)
        isPresented = false
    }
}
