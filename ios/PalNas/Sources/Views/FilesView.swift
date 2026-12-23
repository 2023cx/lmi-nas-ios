import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 文件管理：浏览 / 多选 / 复制 / 剪切 / 粘贴 / 删除 / 重命名 / 新建文件夹 / 排序 / 图片预览。
///
/// 复制和移动在 NAS 上是后台任务（大文件要几十秒），点了之后轮询进度，随时能取消。
struct FilesView: View {
    @EnvironmentObject var app: AppState

    @State private var path = "/home/data"
    @State private var listing: FileListing?
    @State private var loading = false
    @State private var error: String?
    @State private var imageTarget: FileImageTarget?
    @State private var textTarget: FileTextTarget?
    @State private var audioTarget: FileAudioTarget?
    @State private var videoTarget: FileVideoTarget?
    @State private var search = ""

    // 多选与剪贴板
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var clip: Clip?

    // 弹窗
    @State private var renaming: FileEntry?
    @State private var renameText = ""
    @State private var makingFolder = false
    @State private var folderName = ""
    @State private var confirmingDelete = false
    @State private var info: FileEntry?

    // 复制 / 移动的进度
    @State private var job: FopJob?
    @State private var busy = false
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?

    @State private var sort: SortMode = .name

    // 上传 / 下载到本机
    @State private var showPicker = false
    @State private var pickFolder = false
    @State private var transfer: Transfer?
    @State private var transferTask: Task<Void, Never>?
    @State private var shareItem: ShareItem?

    private let imageExts: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "bmp"]
    private let textExts: Set<String> = ["txt", "md", "log", "json", "xml", "csv", "ini", "conf", "cfg", "yaml", "yml", "srt", "ass", "ssa", "vtt", "nfo", "properties"]
    private let audioExts: Set<String> = ["mp3", "flac", "wav", "m4a", "aac", "ogg", "opus", "wma", "ape", "alac", "aiff", "mka"]
    private let videoExts: Set<String> = ["mp4", "mkv", "mov", "avi", "wmv", "flv", "webm", "m4v", "ts", "m2ts", "mts", "mpg", "mpeg", "3gp", "ogv", "rmvb", "rm"]

    private struct Clip: Equatable {
        var mode: String        // copy / move
        var items: [String]     // 完整路径
        var names: [String]
    }

    private enum SortMode: String, CaseIterable {
        case name = "名称"
        case time = "修改时间"
        case size = "大小"
        var icon: String {
            switch self {
            case .name: return "textformat.abc"
            case .time: return "clock"
            case .size: return "arrow.up.arrow.down"
            }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let error, listing == nil {
                    VStack(spacing: 14) {
                        EmptyHint(icon: "folder.badge.questionmark", text: error)
                        HStack(spacing: 12) {
                            Button("重试") { Task { await load() } }
                                .buttonStyle(.bordered)
                            if path != "/" {
                                Button("返回上一级") { Task { await go(parentOf(path)) } }
                                    .buttonStyle(.borderedProminent)
                            }
                        }
                        .tint(Color.palBlue)
                    }
                } else if listing == nil && loading {
                    ProgressView("读取目录…")
                } else {
                    list
                }
            }
            .background(Color.palBg.ignoresSafeArea())
            .navigationTitle(selecting ? "已选 \(selected.count) 项"
                             : ((path as NSString).lastPathComponent.isEmpty ? "文件" : (path as NSString).lastPathComponent))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) { bottomBar }
            .refreshable { await load() }
            .task { await load() }
            .overlay(alignment: .top) { toastView }
            .overlay(alignment: .bottom) { jobView }
            .overlay(alignment: .bottom) { transferView }
            .background(
                Color.clear
                    .sheet(item: $shareItem) { item in
                        ShareSheet(url: item.url)
                    }
            )
            .fullScreenCover(item: $imageTarget) { t in FileImageViewerScreen(target: t) }
            .fullScreenCover(item: $textTarget) { t in FileTextViewerScreen(target: t) }
            .fullScreenCover(item: $audioTarget) { t in FileAudioPlayerScreen(target: t) }
            .fullScreenCover(item: $videoTarget) { t in FileVideoPlayerScreen(target: t) }
            .sheet(item: $info) { e in fileInfo(e) }
            .fileImporter(isPresented: $showPicker,
                          allowedContentTypes: pickFolder ? [.folder] : [.item],
                          allowsMultipleSelection: true) { result in
                handlePick(result)
            }
            .alert("重命名", isPresented: Binding(get: { renaming != nil },
                                                 set: { if !$0 { renaming = nil } })) {
                TextField("新名称", text: $renameText)
                Button("确定") {
                    // 弹窗关闭时上面的 isPresented 绑定会把 renaming 置 nil，
                    // 这里必须先同步把目标条目和新名字抓下来再起异步任务，否则 doRename 里拿到 nil 直接 return（表现为“保存没反应”）
                    let target = renaming
                    let newName = renameText
                    Task { await doRename(target, name: newName) }
                }
                Button("取消", role: .cancel) { renaming = nil }
            } message: {
                Text(renaming?.name ?? "")
            }
            .alert("新建文件夹", isPresented: $makingFolder) {
                TextField("文件夹名称", text: $folderName)
                Button("创建") { Task { await doMkdir() } }
                Button("取消", role: .cancel) { folderName = "" }
            }
            .confirmationDialog(deleteTitle, isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("移到回收站", role: .destructive) { Task { await doDelete() } }
                Button("取消", role: .cancel) {
                    if !selecting { selected = [] }
                }
            } message: {
                Text("删除后可以在 NAS 的回收站里还原")
            }
        }
    }

    // MARK: - 工具栏

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            if selecting {
                Button("全选") { selected = Set(filtered.map { $0.name ?? "" }) }
            } else if path != "/" && path != "/home" {
                Button { Task { await go(parentOf(path)) } } label: {
                    Image(systemName: "chevron.left")
                }
            }
        }
        ToolbarItem(placement: .navigationBarTrailing) {
            if !selecting {
                Button { startPick(folder: false) } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("上传文件")
            }
        }
        ToolbarItem(placement: .navigationBarTrailing) {
            if selecting {
                Button("完成") { endSelect() }
                    .fontWeight(.medium)
            } else {
                Menu {
                    Button { startPick(folder: false) } label: {
                        Label("上传文件", systemImage: "square.and.arrow.up")
                    }
                    Button { startPick(folder: true) } label: {
                        Label("上传文件夹", systemImage: "folder.badge.plus")
                    }
                    Button { folderName = ""; makingFolder = true } label: {
                        Label("新建文件夹", systemImage: "folder.badge.plus")
                    }
                    Button { Task { await load() } } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                    Divider()
                    Picker("排序", selection: $sort) {
                        ForEach(SortMode.allCases, id: \.self) { m in
                            Label(m.rawValue, systemImage: m.icon).tag(m)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        ToolbarItem(placement: .principal) {
            Text(path)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(Color.palMuted)
                .lineLimit(1)
                .truncationMode(.head)
        }
    }

    // MARK: - 列表

    private var filtered: [FileEntry] {
        var items = listing?.entries ?? []
        if !search.isEmpty {
            items = items.filter { ($0.name ?? "").localizedCaseInsensitiveContains(search) }
        }
        // 文件夹永远在前，再按选定的规则排
        return items.sorted { a, b in
            if a.isDir != b.isDir { return a.isDir }
            switch sort {
            case .name:
                return (a.name ?? "").localizedStandardCompare(b.name ?? "") == .orderedAscending
            case .time:
                return (a.mtime ?? 0) > (b.mtime ?? 0)
            case .size:
                return (a.size ?? 0) > (b.size ?? 0)
            }
        }
    }

    private var list: some View {
        List {
            if !filtered.isEmpty {
                Section {
                    ForEach(filtered) { e in row(e) }
                }
            } else {
                EmptyHint(icon: "tray", text: search.isEmpty ? "这个目录是空的" : "没找到匹配的文件")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .searchable(text: $search, prompt: "当前目录内筛选")
        .environment(\.defaultMinListRowHeight, 52)
    }

    private func full(_ e: FileEntry) -> String { join(path, e.name ?? "") }

    private func row(_ e: FileEntry) -> some View {
        Button {
            if selecting {
                toggle(e)
            } else {
                open(e)
            }
        } label: {
            HStack(spacing: 12) {
                if selecting {
                    Image(systemName: selected.contains(e.name ?? "") ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 19))
                        .foregroundColor(selected.contains(e.name ?? "") ? Color.palBlue : Color.palLine)
                }
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(iconColor(e).opacity(0.12))
                        .frame(width: 36, height: 36)
                    Image(systemName: iconName(e))
                        .font(.system(size: 15))
                        .foregroundColor(iconColor(e))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(e.name ?? "")
                        .font(.system(size: 14))
                        .foregroundColor(Color.palText)
                        .lineLimit(1)
                    Text(subtitle(e))
                        .font(.system(size: 11.5))
                        .foregroundColor(Color.palMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if !selecting && e.isDir {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color.palLine)
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.white)
        .contextMenu {
            if !selecting {
                Button { open(e) } label: { Label(e.isDir ? "打开" : "预览", systemImage: e.isDir ? "folder" : "eye") }
                if !e.isDir {
                    Button { download(e) } label: { Label("下载到本机", systemImage: "arrow.down.circle") }
                }
                Button { startRename(e) } label: { Label("重命名", systemImage: "pencil") }
                Button { copyToClip(e, mode: "copy") } label: { Label("复制", systemImage: "doc.on.doc") }
                Button { copyToClip(e, mode: "move") } label: { Label("剪切", systemImage: "scissors") }
                Button { startSelect(e) } label: { Label("选择", systemImage: "checkmark.circle") }
                Button { info = e } label: { Label("属性", systemImage: "info.circle") }
                Divider()
                Button(role: .destructive) {
                    selected = [e.name ?? ""]
                    confirmingDelete = true
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                selected = [e.name ?? ""]
                confirmingDelete = true
            } label: {
                Label("删除", systemImage: "trash")
            }
            Button {
                startRename(e)
            } label: {
                Label("重命名", systemImage: "pencil")
            }
            .tint(Color.palBlue)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if !e.isDir {
                Button { download(e) } label: {
                    Label("下载", systemImage: "arrow.down.circle")
                }
                .tint(Color.palOk)
            }
        }
    }

    private func subtitle(_ e: FileEntry) -> String {
        if e.isDir {
            if let n = e.n, n >= 0 { return n == 0 ? "空文件夹" : "\(n) 项" }
            return "文件夹"
        }
        var bits: [String] = []
        if let k = kindLabel(ext(e.name ?? "")) { bits.append(k) }
        bits.append(Fmt.bytes(e.size))
        if let t = e.mtime, t > 0 {
            bits.append(Fmt.date(Double(t)))
        }
        return bits.joined(separator: " · ")
    }

    private func kindLabel(_ ex: String) -> String? {
        if imageExts.contains(ex) { return "图片" }
        if textExts.contains(ex) { return "文本" }
        if audioExts.contains(ex) { return "音频" }
        if videoExts.contains(ex) { return "视频" }
        return nil
    }

    // MARK: - 底部：剪贴板 / 多选操作

    @ViewBuilder
    private var bottomBar: some View {
        if selecting {
            HStack(spacing: 0) {
                barButton("复制", "doc.on.doc", Color.palBlue) {
                    copySelected(mode: "copy")
                }
                barButton("剪切", "scissors", Color.palBlue) {
                    copySelected(mode: "move")
                }
                barButton("重命名", "pencil", Color.palText, enabled: selected.count == 1) {
                    if let e = filtered.first(where: { selected.contains($0.name ?? "") }) { startRename(e) }
                }
                barButton("删除", "trash", Color.palBad) {
                    confirmingDelete = true
                }
            }
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)
        } else if let c = clip {
            HStack(spacing: 10) {
                Image(systemName: c.mode == "move" ? "scissors" : "doc.on.doc")
                    .font(.system(size: 13))
                    .foregroundColor(Color.palBlue)
                VStack(alignment: .leading, spacing: 1) {
                    Text(c.mode == "move" ? "已剪切 \(c.items.count) 项" : "已复制 \(c.items.count) 项")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color.palText)
                    Text(c.names.prefix(2).joined(separator: "、") + (c.names.count > 2 ? " 等" : ""))
                        .font(.system(size: 11))
                        .foregroundColor(Color.palMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button("取消") { withAnimation { clip = nil } }
                    .font(.system(size: 12.5))
                    .foregroundColor(Color.palMuted)
                Button {
                    Task { await paste() }
                } label: {
                    Text(clip?.mode == "move" ? "移动到此处" : "粘贴到此处")
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(Capsule().fill(Color.palBlue))
                        .foregroundColor(.white)
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)
        }
    }

    private func barButton(_ title: String, _ icon: String, _ color: Color,
                           enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 17))
                Text(title).font(.system(size: 10.5))
            }
            .frame(maxWidth: .infinity)
            .foregroundColor(enabled && !selected.isEmpty ? color : color.opacity(0.35))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled || selected.isEmpty)
    }

    // MARK: - 进度

    @ViewBuilder
    private var jobView: some View {
        if let j = job {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(j.kind == "move" ? "正在移动…" : "正在复制…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white)
                    Spacer(minLength: 4)
                    Text("\(j.percent ?? 0)%")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.white.opacity(0.8))
                    Button {
                        if let id = j.id { Task { try? await app.api?.fileOpCancel(id) } }
                    } label: {
                        Text("取消")
                            .font(.system(size: 12))
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(Capsule().fill(Color.white.opacity(0.18)))
                            .foregroundColor(.white)
                    }
                    .buttonStyle(.plain)
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.2))
                        Capsule().fill(Color.white)
                            .frame(width: max(4, g.size.width * CGFloat(j.percent ?? 0) / 100))
                    }
                }
                .frame(height: 5)
                if let cur = j.current, !cur.isEmpty {
                    Text("\(cur) · \(Fmt.bytes(j.bytes)) / \(Fmt.bytes(j.total_bytes))")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.75))
                        .lineLimit(1)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.06, green: 0.075, blue: 0.10).opacity(0.94)))
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// 上传 / 下载到本机的进度条（底部浮层，可取消）
    @ViewBuilder
    private var transferView: some View {
        if let t = transfer {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(t.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(Int(t.percent * 100))%")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.white.opacity(0.8))
                    Button {
                        transferTask?.cancel()
                    } label: {
                        Text("取消")
                            .font(.system(size: 12))
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(Capsule().fill(Color.white.opacity(0.18)))
                            .foregroundColor(.white)
                    }
                    .buttonStyle(.plain)
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.2))
                        Capsule().fill(Color.white)
                            .frame(width: max(4, g.size.width * CGFloat(min(1, max(0, t.percent)))))
                    }
                }
                .frame(height: 5)
                if !t.detail.isEmpty {
                    Text(t.detail)
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.75))
                        .lineLimit(1)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.06, green: 0.075, blue: 0.10).opacity(0.94)))
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var toastView: some View {
        if let toast {
            Text(toast)
                .font(.system(size: 13))
                .foregroundColor(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Capsule().fill(Color(red: 0.06, green: 0.075, blue: 0.10).opacity(0.92)))
                .padding(.top, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    // MARK: - 操作

    private func open(_ e: FileEntry) {
        let p = full(e)
        let name = e.name ?? ""
        let ex = ext(name)
        if e.isDir {
            Task { await go(p) }
            return
        }
        guard let api = app.api else { return }
        if imageExts.contains(ex) {
            let group = (listing?.entries ?? []).filter { !$0.isDir && imageExts.contains(ext($0.name ?? "")) }
            let items = group.compactMap { item -> FileViewerImage? in
                guard let u = api.streamURL(full(item)) else { return nil }
                return FileViewerImage(url: u, name: item.name ?? "")
            }
            guard !items.isEmpty else { info = e; return }
            let idx = items.firstIndex(where: { $0.name == name }) ?? 0
            imageTarget = FileImageTarget(items: items, index: idx)
        } else if textExts.contains(ex) {
            if let u = api.streamURL(p) { textTarget = FileTextTarget(url: u, name: name) }
            else { info = e }
        } else if audioExts.contains(ex) {
            let group = (listing?.entries ?? []).filter { !$0.isDir && audioExts.contains(ext($0.name ?? "")) }
            let items = group.compactMap { item -> FileAudioTrack? in
                guard let u = api.streamURL(full(item)) else { return nil }
                return FileAudioTrack(url: u, name: item.name ?? "")
            }
            guard !items.isEmpty else { info = e; return }
            let idx = items.firstIndex(where: { $0.name == name }) ?? 0
            audioTarget = FileAudioTarget(tracks: items, index: idx)
        } else if videoExts.contains(ex) {
            if let u = api.streamURL(p) { videoTarget = FileVideoTarget(url: u, name: name) }
            else { info = e }
        } else {
            info = e
        }
    }

    private func toggle(_ e: FileEntry) {
        let n = e.name ?? ""
        if selected.contains(n) { selected.remove(n) } else { selected.insert(n) }
        if selected.isEmpty { selecting = false }
    }

    private func startSelect(_ e: FileEntry) {
        withAnimation(.easeOut(duration: 0.18)) {
            selecting = true
            selected = [e.name ?? ""]
        }
    }

    private func endSelect() {
        withAnimation(.easeOut(duration: 0.18)) {
            selecting = false
            selected = []
        }
    }

    private var selectedItems: [FileEntry] {
        filtered.filter { selected.contains($0.name ?? "") }
    }

    private func copyToClip(_ e: FileEntry, mode: String) {
        withAnimation {
            clip = Clip(mode: mode, items: [full(e)], names: [e.name ?? ""])
            selecting = false
            selected = []
        }
        say(mode == "move" ? "已剪切，去目标文件夹粘贴" : "已复制，去目标文件夹粘贴")
    }

    private func copySelected(mode: String) {
        let items = selectedItems
        guard !items.isEmpty else { return }
        withAnimation {
            clip = Clip(mode: mode, items: items.map { full($0) }, names: items.map { $0.name ?? "" })
            selecting = false
            selected = []
        }
        say(mode == "move" ? "已剪切 \(items.count) 项" : "已复制 \(items.count) 项")
    }

    private func startRename(_ e: FileEntry) {
        renameText = e.name ?? ""
        renaming = e
    }

    private var deleteTitle: String {
        selected.count > 1 ? "删除这 \(selected.count) 项？" : "删除「\(selected.first ?? "")」？"
    }

    private func say(_ s: String, ms: UInt64 = 1800) {
        toastTask?.cancel()
        withAnimation { toast = s }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: ms * 1_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { withAnimation { toast = nil } }
        }
    }

    private func paste() async {
        guard let api = app.api, let c = clip else { return }
        busy = true
        defer { busy = false }
        do {
            let r = try await api.filePaste(src: c.items, dst: path, mode: c.mode)
            guard r.ok != false, var j = r.job else {
                say(r.error ?? "操作没开始")
                return
            }
            j = await poll(j)
            if j.finished == true && j.canceled != true && (j.error ?? "").isEmpty {
                withAnimation { clip = nil }     // 真正成功才清剪贴板；取消/出错的还留着
            }
            if j.canceled == true { say("已取消") }
            else if let e = j.error, !e.isEmpty { say("失败：" + e, ms: 3200) }
            else {
                let n = (j.skipped ?? 0) > 0 ? "（跳过 \(j.skipped!) 项同名）" : ""
                say((j.kind == "move" ? "已移动" : "已复制") + " \(j.done ?? 0) 项" + n)
            }
            await load()
        } catch {
            say(error.localizedDescription, ms: 3200)
        }
    }

    /// 轮询进度，直到任务结束
    private func poll(_ start: FopJob) async -> FopJob {
        guard let api = app.api, let id = start.id else { return start }
        withAnimation { job = start }
        var cur = start
        for _ in 0..<1800 {       // 最多等 15 分钟
            if cur.finished == true { break }
            try? await Task.sleep(nanoseconds: 500_000_000)
            if let s = try? await api.fileOp(id) {
                if let j = s.job { cur = j }
            } else {
                break               // 连不上了，别再空转
            }
            withAnimation(.linear(duration: 0.4)) { job = cur }
        }
        withAnimation { job = nil }
        return cur
    }

    // MARK: - 上传 / 下载到本机

    private func startPick(folder: Bool) {
        pickFolder = folder
        showPicker = true
    }

    private func handlePick(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let err):
            say("选择失败：\(err.localizedDescription)", ms: 3200)
        case .success(let urls):
            guard !urls.isEmpty else { return }
            startUpload(urls)
        }
    }

    private func startUpload(_ urls: [URL]) {
        guard let api = app.api else { return }
        let base = path
        transferTask?.cancel()
        transferTask = Task {
            await runUpload(api: api, urls: urls, base: base)
        }
    }

    private func runUpload(api: PalAPI, urls: [URL], base: String) async {
        let fm = FileManager.default
        var plan: [(local: URL, remote: String, size: Int64)] = []
        var scoped: [URL] = []
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }

        func ensureDir(_ remote: String) async {
            let name = (remote as NSString).lastPathComponent
            guard !name.isEmpty else { return }
            _ = try? await api.fileMkdir(dir: parentOf(remote), name: name)
        }

        func walk(_ local: URL, _ remote: String, isRoot: Bool) async {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: local.path, isDirectory: &isDir) else { return }
            if isDir.boolValue {
                if !isRoot { await ensureDir(remote) }
                let children = (try? fm.contentsOfDirectory(at: local, includingPropertiesForKeys: nil,
                                                            options: [.skipsHiddenFiles])) ?? []
                let sorted = children.sorted {
                    $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
                }
                for ch in sorted {
                    if ch.lastPathComponent.hasPrefix(".") { continue }
                    await walk(ch, join(remote, ch.lastPathComponent), isRoot: false)
                }
            } else {
                let attrs = try? fm.attributesOfItem(atPath: local.path)
                let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                plan.append((local, remote, size))
            }
        }

        for u in urls {
            if u.startAccessingSecurityScopedResource() { scoped.append(u) }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                let remoteDir = join(base, u.lastPathComponent)
                await ensureDir(remoteDir)
                await walk(u, remoteDir, isRoot: true)
            } else {
                await walk(u, join(base, u.lastPathComponent), isRoot: true)
            }
        }

        guard !plan.isEmpty else {
            transfer = nil
            say("这里没有可上传的文件")
            return
        }

        let totalBytes = plan.reduce(Int64(0)) { $0 + $1.size }
        let totalCount = plan.count
        var doneBytes: Int64 = 0
        var doneCount = 0
        var failedCount = 0

        for (idx, item) in plan.enumerated() {
            if Task.isCancelled { break }
            let baseBytes = doneBytes
            transfer = Transfer(kind: "upload",
                                title: "正在上传 \(idx + 1)/\(totalCount) · \(item.local.lastPathComponent)",
                                percent: totalBytes > 0 ? Double(baseBytes) / Double(totalBytes) : 0,
                                detail: Fmt.bytes(item.size))
            do {
                try await api.fileUpload(localURL: item.local, remotePath: item.remote) { sent, _ in
                    let all = baseBytes + sent
                    let pct = totalBytes > 0 ? min(1.0, Double(all) / Double(totalBytes)) : 1.0
                    Task { @MainActor in
                        transfer?.percent = pct
                        transfer?.detail = "\(Fmt.bytes(all)) / \(Fmt.bytes(totalBytes)) · 第 \(idx + 1)/\(totalCount) 个"
                    }
                }
                doneBytes += item.size
                doneCount += 1
            } catch {
                if Task.isCancelled { break }
                failedCount += 1
                continue
            }
        }

        let cancelled = Task.isCancelled
        transfer = nil
        if cancelled {
            say("已取消，成功 \(doneCount)/\(totalCount) 个文件", ms: 2600)
        } else if failedCount > 0 {
            say("上传完成 \(doneCount)/\(totalCount)，失败 \(failedCount) 个", ms: 3000)
        } else {
            say("上传完成 \(doneCount)/\(totalCount) 个文件", ms: 2400)
        }
        await load()
    }

    private func download(_ e: FileEntry) {
        guard let api = app.api, !e.isDir else { return }
        let name = e.name ?? "file"
        let remote = full(e)
        let expect = e.size ?? 0
        transferTask?.cancel()
        transferTask = Task {
            transfer = Transfer(kind: "download", title: "正在下载 \(name)", percent: 0,
                                detail: expect > 0 ? Fmt.bytes(expect) : "")
            let dst = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            do {
                try await api.fileDownload(path: remote, to: dst) { got, total in
                    let t = total > 0 ? total : expect
                    let pct = t > 0 ? min(1.0, Double(got) / Double(t)) : 1.0
                    Task { @MainActor in
                        transfer?.percent = pct
                        transfer?.detail = "\(Fmt.bytes(got)) / \(Fmt.bytes(t))"
                    }
                }
                transfer = nil
                say("已下载 \(name)，可存到「文件」", ms: 2200)
                shareItem = ShareItem(url: dst)
            } catch {
                transfer = nil
                if Task.isCancelled { say("已取消") }
                else { say("下载失败：" + error.localizedDescription, ms: 3200) }
                try? FileManager.default.removeItem(at: dst)
            }
        }
    }

    private func doRename(_ entry: FileEntry?, name raw: String) async {
        guard let api = app.api, let e = entry else { return }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        renaming = nil
        guard !name.isEmpty, name != e.name else { return }
        do {
            let r = try await api.fileRename(path: full(e), name: name)
            if r.ok == false { say(r.error ?? "改名失败", ms: 3000); return }
            say("已重命名")
            if selecting { endSelect() }
            await load()
        } catch {
            say(error.localizedDescription, ms: 3000)
        }
    }

    private func doMkdir() async {
        guard let api = app.api else { return }
        let name = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        makingFolder = false
        folderName = ""
        guard !name.isEmpty else { return }
        do {
            let r = try await api.fileMkdir(dir: path, name: name)
            if r.ok == false { say(r.error ?? "创建失败", ms: 3000); return }
            say("已创建「\(name)」")
            await load()
        } catch {
            say(error.localizedDescription, ms: 3000)
        }
    }

    private func doDelete() async {
        guard let api = app.api else { return }
        let items = selectedItems
        guard !items.isEmpty else { return }
        let paths = items.map { full($0) }
        do {
            let r = try await api.fileDelete(paths: paths)
            if r.ok == false {
                say(r.error ?? "删除失败", ms: 3200)
            } else {
                say("已移到回收站")
            }
            endSelect()
            await load()
        } catch {
            say(error.localizedDescription, ms: 3200)
        }
    }

    private func fileInfo(_ e: FileEntry) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(iconColor(e).opacity(0.12))
                        .frame(width: 46, height: 46)
                    Image(systemName: iconName(e)).font(.system(size: 19)).foregroundColor(iconColor(e))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(e.name ?? "").font(.system(size: 15, weight: .semibold)).lineLimit(2)
                    Text(e.isDir ? "文件夹" : Fmt.bytes(e.size))
                        .font(.system(size: 12)).foregroundColor(Color.palMuted)
                }
                Spacer(minLength: 0)
            }
            Divider()
            infoRow("位置", join(path, e.name ?? ""))
            if let t = e.mtime, t > 0 { infoRow("修改时间", Fmt.date(Double(t))) }
            if let m = e.mode, !m.isEmpty { infoRow("权限", m) }
            if e.isDir, let n = e.n, n >= 0 { infoRow("包含", "\(n) 项") }
            Spacer(minLength: 0)
        }
        .padding(18)
        .presentationDetents([.height(300)])
    }

    private func infoRow(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(k).font(.system(size: 12.5)).foregroundColor(Color.palMuted)
                .frame(width: 62, alignment: .leading)
            Text(v).font(.system(size: 12.5)).foregroundColor(Color.palText)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    // MARK: - 图标

    private func iconName(_ e: FileEntry) -> String {
        if e.isDir { return "folder.fill" }
        let ex = ext(e.name ?? "")
        if imageExts.contains(ex) { return "photo.fill" }
        if videoExts.contains(ex) { return "play.rectangle.fill" }
        if audioExts.contains(ex) { return "music.note" }
        if textExts.contains(ex) { return "doc.text.fill" }
        switch ex {
        case "zip", "7z", "rar", "tar", "gz": return "archivebox.fill"
        case "pdf": return "doc.richtext.fill"
        default: return "doc.fill"
        }
    }

    private func iconColor(_ e: FileEntry) -> Color {
        if e.isDir { return Color.palBlue }
        let ex = ext(e.name ?? "")
        if imageExts.contains(ex) { return Color(red: 0.086, green: 0.639, blue: 0.290) }
        if videoExts.contains(ex) { return Color(red: 0.545, green: 0.361, blue: 0.965) }
        if audioExts.contains(ex) { return Color(red: 0.851, green: 0.467, blue: 0.024) }
        if textExts.contains(ex) { return Color.palBlue }
        return Color.palMuted
    }

    private func ext(_ name: String) -> String {
        (name as NSString).pathExtension.lowercased()
    }

    private func join(_ a: String, _ b: String) -> String {
        a.hasSuffix("/") ? a + b : a + "/" + b
    }

    private func parentOf(_ p: String) -> String {
        let parent = (p as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    // MARK: - 数据

    private func load() async {
        guard let api = app.api else { return }
        loading = true
        do {
            listing = try await api.fileList(path)
            error = nil
        } catch {
            if path == "/home/data" {
                // 有些机器上数据盘不叫 /home/data，退回 /home
                path = "/home"
                if let l = try? await api.fileList("/home") {
                    listing = l
                    self.error = nil
                    loading = false
                    return
                }
            }
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func go(_ p: String) async {
        path = p
        listing = nil
        search = ""
        endSelect()
        await load()
    }
}

// MARK: - 文件上传 / 下载辅助类型

private struct Transfer {
    let kind: String       // upload / download
    let title: String
    var percent: Double
    var detail: String
}

private struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct ImagePreview: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            RemoteImage(url: url, contentMode: .fit)
                .ignoresSafeArea()
            VStack {
                HStack {
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 26))
                            .foregroundColor(.white.opacity(0.85))
                    }
                }
                .padding(16)
                Spacer()
            }
        }
    }
}
