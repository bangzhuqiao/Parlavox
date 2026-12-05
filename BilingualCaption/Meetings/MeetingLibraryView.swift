// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import SwiftUI
import AppKit

// MARK: - 会议库主视图（三栏：分组 / 会议列表 / 会议详情）
//
// 取代旧 NotesListView。会议是聚合根：转写、手记、总结、音频都在会议详情里，
// 文件夹只是可选的逻辑分组。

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
    @Published var leftDraft: CGFloat? = nil
    @Published var listDraft: CGFloat? = nil
}

struct MeetingLibraryView: View {
    @ObservedObject private var library = MeetingLibrary.shared
    @StateObject private var state = MeetingLibraryViewState()
    @StateObject private var layout = MeetingLibraryLayoutState()
    @ObservedObject private var customerLibrary = CustomerLibrary.shared

    @AppStorage("meetingLib.leftCollapsed")   private var leftCollapsed   = false
    @AppStorage("meetingLib.leftManualWidth") private var leftManualWidth: Double = 0
    @AppStorage("meetingLib.listWidth")       private var listManualWidth: Double = 0

    private var fitWidth: CGFloat {
        let font  = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let names = ["全部会议", "未分类", "垃圾箱"]
            + library.folders.map(\.name)
            + customerLibrary.customers.map(\.name)
        return fitLeftWidth(textWidths: names.map { ($0 as NSString).size(withAttributes: attrs).width })
    }
    private var displayLeftWidth: CGFloat {
        leftCollapsed ? 52 : (layout.leftDraft ?? resolveColumnWidth(manual: CGFloat(leftManualWidth), auto: fitWidth))
    }
    private var displayListWidth: CGFloat {
        layout.listDraft ?? resolveColumnWidth(manual: CGFloat(listManualWidth), auto: 250)
    }

    var body: some View {
        HStack(spacing: 0) {
            LibraryFolderPanel(library: library, state: state)
                .frame(width: displayLeftWidth)

            ColumnDivider(
                onDrag: { delta in layout.leftDraft = clampLeftWidth((layout.leftDraft ?? displayLeftWidth) + delta) },
                onEnd:  { if let d = layout.leftDraft { leftManualWidth = Double(d); layout.leftDraft = nil } },
                onDoubleClick: { leftManualWidth = 0 },
                collapseHandle: (leftCollapsed, { leftCollapsed.toggle() })
            )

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
        // 录音停止/离线转写入库后：toast 点「查看」跳到会议库时，新会议自动选中，
        // 不用在列表里翻（v2 评审发现）
        .onChange(of: library.lastCreatedMeetingId) { _, newId in
            guard let newId else { return }
            state.selectedFolderId = nil
            state.selectedCustomerId = nil
            state.selectedMeetingId = newId
        }
    }
}

// MARK: - 列1：分组面板

// MARK: - 列宽纯函数（mirror 测试覆盖）

/// 由各行文本宽度求自适应左列宽：横向开销 = padding10+icon18+间距8+计数余量28+padding10+容器padding8 = 82
func fitLeftWidth(textWidths: [CGFloat]) -> CGFloat {
    min(240, max(140, (textWidths.max() ?? 0) + 82))
}
func resolveColumnWidth(manual: CGFloat, auto: CGFloat) -> CGFloat { manual > 0 ? manual : auto }
func clampLeftWidth(_ w: CGFloat) -> CGFloat { min(240, max(140, w)) }
func clampListWidth(_ w: CGFloat) -> CGFloat { min(320, max(200, w)) }

/// B3 拖放 payload 解析（逗号分隔 UUID 字符串）
private func parseDragPayload(_ payload: [String]) -> [UUID] {
    payload.flatMap { $0.split(separator: ",") }
        .compactMap { UUID(uuidString: String($0).trimmingCharacters(in: .whitespaces)) }
}

struct LibraryFolderPanel: View {
    @ObservedObject var library: MeetingLibrary
    @ObservedObject var state: MeetingLibraryViewState
    @ObservedObject private var customerLibrary = CustomerLibrary.shared
    @AppStorage("meetingLib.leftCollapsed") private var leftCollapsed = false

    var body: some View {
        Group {
            if leftCollapsed { collapsedRail } else { expandedPanel }
        }
        .background(Color.secondary.opacity(0.04))
        .background(
            Button("") { leftCollapsed.toggle() }
                .keyboardShortcut("s", modifiers: [.option, .command])
                .opacity(0)
        )
    }

    // MARK: 展开态（无任何折叠条件）

    @ViewBuilder private var expandedPanel: some View {
        VStack(spacing: 0) {
            HStack {
                Text("会议库").font(.headline)
                Spacer()
                Button { state.showNewFolder = true } label: {
                    Image(systemName: "folder.badge.plus").foregroundColor(.secondary)
                }
                .buttonStyle(.plain).help("新建文件夹")
            }
            .padding(.horizontal, 12).padding(.vertical, 10)

            Divider()

            ScrollView {
                VStack(spacing: 2) {
                    LibraryFolderButton(
                        icon: "tray.full.fill", name: "全部会议",
                        count: library.activeMeetings.count,
                        color: .accentColor, isSelected: state.selectedFolderId == nil
                    ) { state.selectedFolderId = nil; state.selectedCustomerId = nil; state.selectedMeetingId = nil }

                    LibraryFolderButton(
                        icon: "tray", name: "未分类",
                        count: library.meetings(inFolder: nil).count,
                        color: .secondary,
                        isSelected: state.selectedFolderId == MeetingLibraryViewState.uncategorizedId
                    ) { state.selectedFolderId = MeetingLibraryViewState.uncategorizedId; state.selectedCustomerId = nil; state.selectedMeetingId = nil }
                    .dropDestination(for: String.self) { payload, _ in
                        parseDragPayload(payload).forEach { library.moveMeeting($0, toFolder: nil) }
                        state.selectedMeetingIds = []; state.selectionAnchor = nil
                        return true
                    }

                    if !library.folders.isEmpty {
                        Divider().padding(.horizontal, 8).padding(.vertical, 2)
                        ForEach(library.folders.filter { $0.parentId == nil }.sorted { $0.sortOrder < $1.sortOrder }) { folder in
                            LibraryFolderRow(folder: folder, library: library, state: state)
                        }
                    }

                    Divider().padding(.horizontal, 8).padding(.vertical, 4)

                    LibraryFolderButton(
                        icon: "trash.fill", name: "垃圾箱",
                        count: library.trashedMeetings.count,
                        color: library.trashedMeetings.isEmpty ? .secondary : .red,
                        isSelected: state.selectedFolderId == NoteFolder.trashId
                    ) { state.selectedFolderId = NoteFolder.trashId; state.selectedCustomerId = nil; state.selectedMeetingId = nil }
                    .dropDestination(for: String.self) { payload, _ in
                        parseDragPayload(payload).forEach { library.deleteMeeting($0) }
                        state.selectedMeetingIds = []; state.selectionAnchor = nil
                        return true
                    }

                    Divider().padding(.horizontal, 8).padding(.vertical, 4)

                    HStack {
                        Text("客户").font(.caption).foregroundColor(.secondary)
                        Spacer()
                        Button { state.showNewCustomer = true } label: {
                            Image(systemName: "person.badge.plus").foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain).help("新建客户")
                    }
                    .padding(.horizontal, 10).padding(.vertical, 2)

                    ForEach(customerLibrary.customers.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { customer in
                        LibraryCustomerRow(customer: customer, library: library, state: state, customerLibrary: customerLibrary)
                    }
                }
                .padding(.vertical, 6).padding(.horizontal, 4)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: 折叠态图标轨（独立视图树，52pt，无任何展开态残留）

    @ViewBuilder private var collapsedRail: some View {
        VStack(spacing: 0) {
            Button { state.showNewFolder = true } label: {
                Image(systemName: "folder.badge.plus").foregroundColor(.secondary)
            }
            .buttonStyle(.plain).help("新建文件夹")
            .padding(.vertical, 10)

            Divider()

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 2) {
                    LibraryFolderButton(
                        icon: "tray.full.fill", name: "全部会议",
                        count: library.activeMeetings.count,
                        color: .accentColor, isSelected: state.selectedFolderId == nil,
                        collapsed: true
                    ) { state.selectedFolderId = nil; state.selectedCustomerId = nil; state.selectedMeetingId = nil }

                    LibraryFolderButton(
                        icon: "tray", name: "未分类",
                        count: library.meetings(inFolder: nil).count,
                        color: .secondary,
                        isSelected: state.selectedFolderId == MeetingLibraryViewState.uncategorizedId,
                        collapsed: true
                    ) { state.selectedFolderId = MeetingLibraryViewState.uncategorizedId; state.selectedCustomerId = nil; state.selectedMeetingId = nil }
                    .dropDestination(for: String.self) { payload, _ in
                        parseDragPayload(payload).forEach { library.moveMeeting($0, toFolder: nil) }
                        state.selectedMeetingIds = []; state.selectionAnchor = nil
                        return true
                    }

                    ForEach(library.folders.filter { $0.parentId == nil }.sorted { $0.sortOrder < $1.sortOrder }) { folder in
                        LibraryFolderRow(folder: folder, library: library, state: state)
                    }

                    LibraryFolderButton(
                        icon: "trash.fill", name: "垃圾箱",
                        count: library.trashedMeetings.count,
                        color: library.trashedMeetings.isEmpty ? .secondary : .red,
                        isSelected: state.selectedFolderId == NoteFolder.trashId,
                        collapsed: true
                    ) { state.selectedFolderId = NoteFolder.trashId; state.selectedCustomerId = nil; state.selectedMeetingId = nil }
                    .dropDestination(for: String.self) { payload, _ in
                        parseDragPayload(payload).forEach { library.deleteMeeting($0) }
                        state.selectedMeetingIds = []; state.selectionAnchor = nil
                        return true
                    }

                    Button { state.showNewCustomer = true } label: {
                        Image(systemName: "person.badge.plus").foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain).help("新建客户")
                    .padding(.vertical, 4)

                    ForEach(customerLibrary.customers.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { customer in
                        LibraryCustomerRow(customer: customer, library: library, state: state, customerLibrary: customerLibrary)
                    }
                }
                .padding(.vertical, 6).padding(.horizontal, 2)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(width: 52)
        .frame(maxHeight: .infinity)
    }
}

final class RenameState: ObservableObject {
    @Published var isRenaming = false
    @Published var text = ""
}

typealias LibraryFolderRowState = RenameState

struct LibraryFolderRow: View {
    let folder: NoteFolder
    @ObservedObject var library: MeetingLibrary
    @ObservedObject var state: MeetingLibraryViewState
    @StateObject private var rowState = LibraryFolderRowState()
    @AppStorage("meetingLib.leftCollapsed") private var leftCollapsed = false

    var body: some View {
        Group {
            if rowState.isRenaming && !folder.isDefault {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill").foregroundColor(.accentColor).frame(width: 18)
                    TextField("", text: $rowState.text, onCommit: commitRename)
                        .textFieldStyle(.plain).font(.body)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.1)))
            } else {
                LibraryFolderButton(
                    icon: folder.isDefault ? "folder.fill" : "folder",
                    name: folder.name,
                    count: library.meetings(inFolder: folder.id).count,
                    color: .accentColor,
                    isSelected: state.selectedFolderId == folder.id,
                    collapsed: leftCollapsed
                ) { state.selectedFolderId = folder.id; state.selectedCustomerId = nil; state.selectedMeetingId = nil }
                .dropDestination(for: String.self) { payload, _ in
                    parseDragPayload(payload).forEach { library.moveMeeting($0, toFolder: folder.id) }
                    state.selectedMeetingIds = []; state.selectionAnchor = nil
                    return true
                }
                .contextMenu {
                    if !folder.isDefault {
                        Button("重命名") {
                            leftCollapsed = false   // 折叠态自动展开，52pt 放不下 TextField
                            rowState.text = folder.name
                            rowState.isRenaming = true
                        }
                        Divider()
                        Button("删除文件夹", role: .destructive) {
                            library.deleteFolder(folder)
                            if state.selectedFolderId == folder.id {
                                state.selectedFolderId = nil
                                state.selectedCustomerId = nil
                                state.selectedMeetingId = nil
                            }
                        }
                    }
                }
            }
        }
    }

    private func commitRename() {
        let name = rowState.text.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { library.renameFolder(folder, to: name) }
        rowState.isRenaming = false
    }
}

struct LibraryFolderButton: View {
    let icon: String
    let name: String
    let count: Int
    let color: Color
    let isSelected: Bool
    var collapsed: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if collapsed {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: icon)
                        .foregroundColor(isSelected ? .white : color)
                        .frame(width: 32, height: 24)
                    if count > 0 {
                        Text("\(count)")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(isSelected ? color : .white)
                            .padding(.horizontal, 3).padding(.vertical, 1)
                            .background(Capsule().fill(isSelected ? Color.white.opacity(0.85) : color))
                            .offset(x: 6, y: -4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(isSelected ? color : Color.clear))
            } else {
                HStack(spacing: 8) {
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
        }
        .buttonStyle(.plain)
        .help(collapsed ? "\(name)（\(count)）" : "")
    }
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

// MARK: - 客户行

private let customerEmerald = Color(red: 0.15, green: 0.50, blue: 0.38)

typealias LibraryCustomerRowState = RenameState

struct LibraryCustomerRow: View {
    let customer: Customer
    @ObservedObject var library: MeetingLibrary
    @ObservedObject var state: MeetingLibraryViewState
    @ObservedObject var customerLibrary: CustomerLibrary
    @StateObject private var rowState = LibraryCustomerRowState()
    @AppStorage("meetingLib.leftCollapsed") private var leftCollapsed = false

    private var meetingCount: Int {
        library.activeMeetings.filter { $0.customerId == customer.id }.count
    }

    var body: some View {
        Group {
            if rowState.isRenaming {
                HStack(spacing: 6) {
                    Image(systemName: "person.fill").foregroundColor(customerEmerald).frame(width: 18)
                    TextField("", text: $rowState.text, onCommit: commitRename)
                        .textFieldStyle(.plain).font(.body)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7).fill(customerEmerald.opacity(0.1)))
            } else {
                LibraryFolderButton(
                    icon: "person.fill",
                    name: customer.name,
                    count: meetingCount,
                    color: customerEmerald,
                    isSelected: state.selectedCustomerId == customer.id,
                    collapsed: leftCollapsed
                ) {
                    state.selectedCustomerId = customer.id
                    state.selectedFolderId = nil
                    state.selectedMeetingId = nil
                }
                .contextMenu {
                    Button("重命名") {
                        leftCollapsed = false   // 折叠态自动展开
                        rowState.text = customer.name
                        rowState.isRenaming = true
                    }
                    Divider()
                    // G2：删除客户时清理选中态（照 deleteFolder 模式）
                    Button("删除客户", role: .destructive) {
                        customerLibrary.deleteCustomer(customer)
                        if state.selectedCustomerId == customer.id {
                            state.selectedCustomerId = nil
                            state.selectedMeetingId = nil
                        }
                    }
                }
            }
        }
    }

    private func commitRename() {
        let name = rowState.text.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { customerLibrary.renameCustomer(customer, to: name) }
        rowState.isRenaming = false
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

    var isTrash: Bool { state.selectedFolderId == NoteFolder.trashId }

    var meetings: [Meeting] {
        if let cid = state.selectedCustomerId {
            return library.activeMeetings.filter { $0.customerId == cid }
        }
        if isTrash { return library.trashedMeetings }
        if state.selectedFolderId == nil { return library.activeMeetings }
        if state.selectedFolderId == MeetingLibraryViewState.uncategorizedId { return library.meetings(inFolder: nil) }
        return library.meetings(inFolder: state.selectedFolderId)
    }

    var panelTitle: String {
        if let cid = state.selectedCustomerId {
            return customerLibrary.customers.first { $0.id == cid }?.name ?? "客户"
        }
        if isTrash { return "垃圾箱" }
        guard let fid = state.selectedFolderId else { return "全部会议" }
        if fid == MeetingLibraryViewState.uncategorizedId { return "未分类" }
        return library.folders.first { $0.id == fid }?.name ?? "会议"
    }

    @ViewBuilder
    private var meetingListContent: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(meetings) { meeting in
                    MeetingRowButton(
                        meeting: meeting,
                        isSelected: state.selectedMeetingIds.contains(meeting.id),
                        isPrimary: state.selectedMeetingId == meeting.id,
                        isTrash: isTrash,
                        library: library,
                        state: state,
                        meetings: meetings
                    )
                }
            }
            .padding(.vertical, 6).padding(.horizontal, 4)
        }
    }

    var body: some View {
        panelContent
            .background(Color(.windowBackgroundColor))
            .focusable()
            .focusEffectDisabled(true)
            .onKeyPress(.escape) { state.selectedMeetingIds = []; state.selectionAnchor = nil; return .handled }
            .onKeyPress("a") {
                guard NSEvent.modifierFlags.contains(.command) else { return .ignored }
                state.selectedMeetingIds = Set(meetings.map(\.id)); return .handled
            }
            .onKeyPress(.delete) {
                let toDelete = state.selectedMeetingIds.intersection(Set(meetings.map(\.id)))
                batchSoftDelete(toDelete); return .handled
            }
            .onChange(of: library.meetings) { _, _ in reconcileSelection() }
            .onChange(of: state.selectedFolderId) { _, _ in clearSelection() }
            .onChange(of: state.selectedCustomerId) { _, _ in clearSelection() }  // G1：切客户清多选
            .onChange(of: panelState.searchQuery) { _, q in if !q.isEmpty { clearSelection() } }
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

    @ViewBuilder
    private var panelContent: some View {
        VStack(spacing: 0) {
            HStack {
                Text(panelTitle).font(.headline)
                Text("(\(meetings.count))").font(.caption).foregroundColor(.secondary)
                Spacer()
                if panelState.isSearchActive {
                    Text("\(panelState.searchResults.count) 场").font(.caption2).foregroundColor(.secondary)
                }
                if isTrash && !library.trashedMeetings.isEmpty {
                    Button("清空垃圾箱") { panelState.showEmptyTrashAlert = true }
                        .foregroundColor(.red).font(.caption)
                        .help("永久删除垃圾箱中的所有会议，不可恢复")
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)

            // 搜索框（垃圾箱不可搜）
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary).font(.caption)
                TextField("搜索会议…", text: $panelState.searchQuery)
                    .textFieldStyle(.plain).font(.body)
                    .disabled(isTrash)
                if panelState.isSearchActive {
                    Button { panelState.searchQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("清除搜索")
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color(NSColor.controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 10).padding(.bottom, 6)
            .onChange(of: panelState.searchQuery) { _, query in
                // 300ms 防抖：取消上一次未执行的搜索，快速输入只触发最后一次全量扫描
                panelState.searchTask?.cancel()
                panelState.searchTask = Task {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        panelState.searchResults = library.search(query: query)
                    }
                }
            }

            Divider()

            if meetings.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: isTrash ? "trash" : "waveform.and.mic")
                        .font(.largeTitle).foregroundColor(.secondary)
                    Text(isTrash ? "垃圾箱为空" : "暂无会议").foregroundColor(.secondary)
                    if !isTrash {
                        Text("录音停止后会议自动出现在这里")
                            .font(.caption).foregroundColor(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if panelState.isSearchActive {
                // 搜索结果视图
                SearchResultsView(
                    results: panelState.searchResults,
                    query: panelState.searchQuery,
                    state: state
                )
            } else {
                meetingListContent
            }
        }
    }

    // MARK: - 批量操作辅助

    private func batchSoftDelete(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        ids.forEach { library.deleteMeeting($0) }
        clearSelection()   // C4
    }

    private func clearSelection() {
        state.selectedMeetingIds = []
        state.selectionAnchor = nil
    }

    private func reconcileSelection() {
        // C1：library.meetings 变化后清理失效的选中状态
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
                        Text("待校准")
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
                    // C2: 消费后置 nil，保证同一会议重复点击可再次触发
                    state.searchJumpTab = nil
                    state.searchJumpSegmentIndex = nil
                }
                .id(meeting.id)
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
            // 可编辑标题
            TextField("标题", text: $s.title, onCommit: commitTitle)
                .font(.title2.bold()).textFieldStyle(.plain)
                .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 2)

            // 元数据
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
                if meeting.hasTranscript && !meeting.speakerCalibrated {
                    Text("·")
                    Text("待校准")
                        .font(.caption2)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Color.orange.opacity(0.15)))
                        .foregroundColor(.orange)
                        .help("说话人标签来自停顿启发式；声纹回填后自动转为真实分人")
                    // 有音频：可重试声纹回填
                    if meeting.hasAudio {
                        if asrManager.diarizationRetryInProgress {
                            ProgressView().controlSize(.small).scaleEffect(0.7)
                            Text("回填中…")
                        } else {
                            Button("重试回填") {
                                guard SpeakerKitService.shared.isReady else {
                                    SpeakerKitService.shared.prepare()   // 顺手触发预热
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
                        // 无音频（文件转写等）：无回填路径，提供手动消除
                        Button("不再提示") { library.dismissCalibrationBadge(meetingId: meeting.id) }
                            .font(.caption2).buttonStyle(.bordered).controlSize(.mini)
                            .help("此会议无音频，无法运行声纹回填，手动消除提示")
                    }
                }
                if meeting.isDeleted {
                    Text("·")
                    Image(systemName: "trash").foregroundColor(.red).font(.caption2)
                    Text("已删除").font(.caption2).foregroundColor(.red)
                }
            }
            .font(.caption2).foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.bottom, 10)

            HStack(spacing: 12) {
                Picker("", selection: $s.activeTab) {
                    ForEach(MeetingDetailState.Tab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)

                Spacer()

                // 显示模式迷你控件：仅转写 Tab 可见，small 尺寸与主 Tab 拉开视觉权重
                if s.activeTab == .transcript {
                    Picker("", selection: $s.transcriptViewMode) {
                        ForEach(MeetingDetailState.TranscriptViewMode.allCases, id: \.self) {
                            Text($0.rawValue).tag($0)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 140)
                    .help("「逐段」原始分段；「按发言人」连续同一说话人合并显示（不改数据）")
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 10)

            Divider()

            switch s.activeTab {
            case .transcript:
                MeetingTranscriptEditorView(meeting: meeting, library: library,
                                           viewMode: s.transcriptViewMode,
                                           jumpToIndex: s.pendingJumpIndex,
                                           jumpNonce: s.jumpNonce,
                                           onJumpHandled: { s.pendingJumpIndex = nil })
                    // 回填成功后校准标志翻转 → 重建编辑器，从磁盘加载新说话人标签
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
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(library.buildMarkdown(for: meeting), forType: .string)
                    s.copied = true
                    Task { try? await Task.sleep(nanoseconds: 1_500_000_000); s.copied = false }
                } label: {
                    Label(s.copied ? "已复制" : "复制全文",
                          systemImage: s.copied ? "checkmark.circle.fill" : "doc.on.doc")
                        .foregroundColor(s.copied ? .green : nil)
                }

                Menu {
                    ForEach(MeetingLibrary.MeetingExportFormat.allCases) { fmt in
                        Button(fmt.displayName) { library.exportMeeting(meeting, format: fmt) }
                    }
                } label: { Label("导出", systemImage: "square.and.arrow.up") }

                if !library.folders.isEmpty {
                    Menu {
                        Button("未分类") { library.moveMeeting(meeting.id, toFolder: nil) }
                        Divider()
                        ForEach(library.folders.filter { $0.id != meeting.folderId }) { folder in
                            Button(folder.name) { library.moveMeeting(meeting.id, toFolder: folder.id) }
                        }
                    } label: { Label("移动到", systemImage: "folder") }
                }

                if !customerLibrary.customers.isEmpty {
                    Menu {
                        Button("无关联") { library.assignCustomer(meeting.id, to: nil) }
                        Divider()
                        ForEach(customerLibrary.customers.filter { $0.id != meeting.customerId }) { c in
                            Button(c.name) { library.assignCustomer(meeting.id, to: c.id) }
                        }
                    } label: { Label("关联客户", systemImage: "person") }
                }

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
