import SwiftUI
import UIKit

/// 百度网盘分享转存：粘贴分享链接 → 解析内容 → 选择目标目录 → 转存。
struct PanShareSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    var onDone: () -> Void

    @State private var link = ""
    @State private var pwd = ""
    @State private var dir = "/掌纳思转存"
    @State private var inspecting = false
    @State private var transferring = false
    @State private var result: PanShareInspect?
    @State private var finished: PanShareTransfer?
    @State private var message: String?
    @State private var messageIsError = false
    @State private var showDirPicker = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    heroCard
                    if let finished {
                        successCard(finished)
                    } else {
                        inputCard
                        if let message {
                            messageBanner
                        }
                        if let r = result, r.ok == true {
                            resultCard(r)
                            directoryCard
                            transferSection
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .padding(.bottom, 10)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.palBg.ignoresSafeArea())
            .navigationTitle("分享转存")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(finished == nil ? "取消" : "完成") {
                        if finished != nil { onDone() }
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showDirPicker) {
                PanDirPickerSheet(initialDir: dir) { picked in
                    dir = panNormalizeDir(picked)
                }
                .environmentObject(app)
            }
        }
    }

    // MARK: - 顶部说明

    private var heroCard: some View {
        ZStack(alignment: .leading) {
            LinearGradient(colors: [Color.palBlue, Color.palBlueSoft],
                           startPoint: .topLeading,
                           endPoint: .bottomTrailing)
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 48, height: 48)
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundColor(.white)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("百度网盘分享转存")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.white)
                    Text(finished == nil ? "粘贴分享链接，解析后存入指定网盘目录" : "分享内容已经保存到你的百度网盘")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.86))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: Color.palBlue.opacity(0.22), radius: 12, y: 6)
    }

    // MARK: - 输入区

    private var canInspect: Bool {
        !inspecting && !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("分享链接")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(Color.palMuted)
                Spacer(minLength: 0)
                Button {
                    if let s = UIPasteboard.general.string,
                       !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        link = s
                        if pwd.isEmpty, let p = panExtractPwd(s) {
                            pwd = p
                        }
                        result = nil
                        message = nil
                    }
                } label: {
                    Label("粘贴", systemImage: "doc.on.clipboard")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Color.palBlue)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.palBlue.opacity(0.10)))
                }
                .buttonStyle(CardButtonStyle())
            }

            TextField("粘贴百度网盘分享链接或整段分享文案", text: $link, axis: .vertical)
                .lineLimit(3...6)
                .font(.system(size: 13))
                .foregroundColor(Color.palText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.palField))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.palLine, lineWidth: 0.8))
                .onChange(of: link) { value in
                    if result != nil { result = nil }
                    if message != nil { message = nil }
                    if pwd.isEmpty, let p = panExtractPwd(value) {
                        pwd = p
                    }
                }

            HStack(spacing: 8) {
                Image(systemName: "key.fill")
                    .font(.system(size: 11))
                    .foregroundColor(Color.palMuted)
                TextField("提取码（选填，粘贴链接后自动识别）", text: $pwd)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: pwd) { value in
                        if value.count > 4 {
                            pwd = String(value.prefix(4))
                        }
                    }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.palField))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.palLine, lineWidth: 0.8))

            PillButton(title: "解析分享链接", primary: true, busy: inspecting) {
                Task { await inspect() }
            }
            .opacity(inspecting ? 0.72 : (canInspect ? 1 : 0.55))
            .disabled(!canInspect)
        }
        .cardBackground(padding: 14)
    }

    private var messageBanner: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: messageIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 14))
                .foregroundColor(messageIsError ? Color.palBad : Color.palOk)
                .padding(.top, 1)
            Text(message ?? "")
                .font(.system(size: 12.5))
                .foregroundColor(messageIsError ? Color.palBad : Color.palText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill((messageIsError ? Color.palBad : Color.palOk).opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke((messageIsError ? Color.palBad : Color.palOk).opacity(0.18), lineWidth: 0.8)
        )
    }

    // MARK: - 解析结果

    private func resultCard(_ r: PanShareInspect) -> some View {
        let files = r.files ?? []
        let shown = Array(files.prefix(8))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.palBlue.opacity(0.10))
                        .frame(width: 38, height: 38)
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 15))
                        .foregroundColor(Color.palBlue)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.title ?? "百度网盘分享")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Color.palText)
                        .lineLimit(2)
                    Text("解析成功 · 根目录共 \(r.total ?? files.count) 项")
                        .font(.system(size: 11.5))
                        .foregroundColor(Color.palOk)
                }
                Spacer(minLength: 0)
            }

            if !shown.isEmpty {
                VStack(spacing: 0) {
                    ForEach(shown) { f in
                        HStack(spacing: 9) {
                            Image(systemName: f.isDir ? "folder.fill" : "doc.fill")
                                .font(.system(size: 13))
                                .foregroundColor(f.isDir ? Color.palBlue : Color.palMuted)
                                .frame(width: 22)
                            Text(f.name ?? "未命名")
                                .font(.system(size: 12.5))
                                .foregroundColor(Color.palText)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(f.isDir ? "文件夹" : Fmt.bytes(f.size))
                                .font(.system(size: 11))
                                .foregroundColor(Color.palMuted)
                        }
                        .padding(.vertical, 7)
                        if f.id != (shown.last?.id ?? -1) {
                            Divider().overlay(Color.palLine)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.palField))
            }

            if files.count > shown.count {
                Text("还有 \(files.count - shown.count) 项未在预览中展开")
                    .font(.system(size: 11))
                    .foregroundColor(Color.palMuted)
            }
        }
        .cardBackground(padding: 14)
    }

    // MARK: - 目标目录

    private var directoryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("转存到")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(Color.palMuted)

            Button {
                showDirPicker = true
            } label: {
                HStack(spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.palBlue.opacity(0.10))
                            .frame(width: 36, height: 36)
                        Image(systemName: "folder.fill")
                            .font(.system(size: 15))
                            .foregroundColor(Color.palBlue)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(panDirName(dir))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(Color.palText)
                            .lineLimit(1)
                        Text(dir)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(Color.palMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Text("更改")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color.palBlue)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color.palLine)
                }
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.palField))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.palLine, lineWidth: 0.8))
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(CardButtonStyle())

            HStack(spacing: 8) {
                quickDirChip("根目录", "/")
                quickDirChip("掌纳思转存", "/掌纳思转存")
                Spacer(minLength: 0)
            }

            Text("可进入任意子目录，或新建文件夹；不存在的目录会在转存时自动创建。")
                .font(.system(size: 11))
                .foregroundColor(Color.palMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .cardBackground(padding: 14)
    }

    private func quickDirChip(_ title: String, _ path: String) -> some View {
        let active = panNormalizeDir(dir) == panNormalizeDir(path)
        return Button {
            dir = panNormalizeDir(path)
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(active ? Color.white : Color.palBlue)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(active ? Color.palBlue : Color.palBlue.opacity(0.10)))
        }
        .buttonStyle(CardButtonStyle())
    }

    private var transferSection: some View {
        VStack(spacing: 8) {
            PillButton(title: "确认转存到此目录", primary: true, busy: transferring) {
                Task { await transfer() }
            }
            .opacity(transferring ? 0.72 : 1)
            .disabled(transferring)

            Text("目标：\(dir)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Color.palMuted)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    // MARK: - 完成页

    private func successCard(_ done: PanShareTransfer) -> some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(Color.palOk.opacity(0.12))
                    .frame(width: 76, height: 76)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 38))
                    .foregroundColor(Color.palOk)
            }
            VStack(spacing: 6) {
                Text("转存完成")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(Color.palText)
                Text(done.msg ?? "已转存到 \(done.dir ?? dir)")
                    .font(.system(size: 12.5))
                    .foregroundColor(Color.palMuted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 0) {
                successInfoRow(icon: "folder.fill", label: "保存位置", value: done.dir ?? dir)
                Divider().overlay(Color.palLine)
                successInfoRow(icon: "doc.on.doc.fill", label: "转存数量", value: "\(done.count ?? 0) 项")
            }
            .padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.palField))

            PillButton(title: "再转存一个", primary: true) {
                resetForAnother()
            }

            Button("完成") {
                onDone()
                dismiss()
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundColor(Color.palBlue)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity)
        .cardBackground(padding: 18)
    }

    private func successInfoRow(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundColor(Color.palBlue)
                .frame(width: 20)
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(Color.palMuted)
            Spacer(minLength: 10)
            Text(value)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundColor(Color.palText)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 11)
    }

    // MARK: - 动作

    private func setMessage(_ text: String, _ isError: Bool) {
        message = text
        messageIsError = isError
    }

    private func resetForAnother() {
        link = ""
        pwd = ""
        result = nil
        finished = nil
        message = nil
        messageIsError = false
        inspecting = false
        transferring = false
    }

    private func inspect() async {
        let url = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            setMessage("请先粘贴百度网盘分享链接或分享文案", true)
            return
        }
        guard let api = app.api else {
            setMessage("还没有连接 NAS，请先在设置里配置服务器。", true)
            return
        }
        inspecting = true
        message = nil
        result = nil
        finished = nil
        do {
            let r = try await api.panShareInspect(url: url,
                                                  pwd: pwd.trimmingCharacters(in: .whitespacesAndNewlines))
            if r.ok == true {
                result = r
                if dir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    dir = panNormalizeDir(r.dir_suggest ?? "/掌纳思转存")
                }
                if (r.files ?? []).isEmpty {
                    setMessage("分享里没有可转存的文件", true)
                }
            } else {
                setMessage(r.error ?? "解析分享失败，请检查链接或提取码", true)
            }
        } catch {
            setMessage(error.localizedDescription, true)
        }
        inspecting = false
    }

    private func transfer() async {
        guard let r = result, let token = r.share_token, !token.isEmpty else {
            setMessage("请先解析分享链接", true)
            return
        }
        guard let api = app.api else {
            setMessage("还没有连接 NAS，请先在设置里配置服务器。", true)
            return
        }
        let target = panNormalizeDir(dir)
        transferring = true
        message = nil
        do {
            let t = try await api.panShareTransfer(token: token, dir: target)
            if t.ok == true {
                finished = t
                result = nil
                message = nil
                onDone()
            } else {
                setMessage(t.error ?? "转存失败，请稍后重试", true)
            }
        } catch {
            setMessage(error.localizedDescription, true)
        }
        transferring = false
    }
}

// MARK: - 目录选择

struct PanDirPickerSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    let initialDir: String
    let onPick: (String) -> Void

    @State private var path: String
    @State private var folders: [PanFile] = []
    @State private var loading = false
    @State private var loadError: String?
    @State private var showNewFolder = false
    @State private var newFolderName = ""

    init(initialDir: String, onPick: @escaping (String) -> Void) {
        let d = panNormalizeDir(initialDir)
        self.initialDir = d
        self.onPick = onPick
        _path = State(initialValue: d)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    pathCard
                    if let loadError {
                        errorCard(loadError)
                    }
                    if loading && folders.isEmpty {
                        VStack(spacing: 10) {
                            ProgressView()
                            Text("正在读取目录…")
                                .font(.system(size: 12.5))
                                .foregroundColor(Color.palMuted)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 44)
                        .cardBackground(padding: 14)
                    } else if folders.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "folder")
                                .font(.system(size: 30))
                                .foregroundColor(Color.palMuted.opacity(0.55))
                            Text("这里没有子文件夹")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundColor(Color.palText)
                            Text("可以直接转存到当前目录，或新建一个文件夹。")
                                .font(.system(size: 12))
                                .foregroundColor(Color.palMuted)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 30)
                        .cardBackground(padding: 14)
                    } else {
                        folderList
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .padding(.bottom, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await load() }
            .background(Color.palBg.ignoresSafeArea())
            .navigationTitle("选择转存目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await load() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(loading)
                }
            }
            .safeAreaInset(edge: .bottom) {
                bottomBar
            }
            .task { await load() }
            .alert("新建文件夹", isPresented: $showNewFolder) {
                TextField("文件夹名称", text: $newFolderName)
                Button("取消", role: .cancel) { newFolderName = "" }
                Button("选择") { pickNewFolder() }
            } message: {
                Text("该文件夹会在转存时自动创建")
            }
        }
    }

    private var pathCard: some View {
        HStack(spacing: 10) {
            Button {
                Task { await go(panParentDir(path)) }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(path == "/" ? Color.palLine : Color.palBlue)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.palField))
            }
            .buttonStyle(CardButtonStyle())
            .disabled(path == "/" || loading)

            VStack(alignment: .leading, spacing: 2) {
                Text(panDirName(path))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(Color.palText)
                    .lineLimit(1)
                Text(path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color.palMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)

            if path != "/" {
                Button("根目录") {
                    Task { await go("/") }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Color.palBlue)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.palBlue.opacity(0.10)))
                .buttonStyle(CardButtonStyle())
            }
        }
        .cardBackground(padding: 12)
    }

    private func errorCard(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundColor(Color.palBad)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundColor(Color.palBad)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("重试") {
                Task { await load() }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(Color.palBlue)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.palBad.opacity(0.07)))
    }

    private var folderList: some View {
        VStack(spacing: 0) {
            ForEach(folders) { f in
                Button {
                    let next = f.path ?? panJoin(path, f.name ?? "")
                    Task { await go(next) }
                } label: {
                    HStack(spacing: 11) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.palBlue.opacity(0.10))
                                .frame(width: 34, height: 34)
                            Image(systemName: "folder.fill")
                                .font(.system(size: 14))
                                .foregroundColor(Color.palBlue)
                        }
                        Text(f.name ?? "未命名")
                            .font(.system(size: 13.5))
                            .foregroundColor(Color.palText)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color.palLine)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(CardButtonStyle())
                if f.id != (folders.last?.id ?? -1) {
                    Divider().overlay(Color.palLine).padding(.leading, 58)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.palLine.opacity(0.6), lineWidth: 0.6))
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 12))
                    .foregroundColor(Color.palBlue)
                Text(path)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Color.palText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                PillButton(title: "新建文件夹", tint: .palBlue) {
                    newFolderName = ""
                    showNewFolder = true
                }
                .frame(width: 118)
                PillButton(title: "转存到这里", primary: true) {
                    onPick(panNormalizeDir(path))
                    dismiss()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(
            Color.white
                .overlay(Rectangle().fill(Color.palLine.opacity(0.7)).frame(height: 0.6), alignment: .top)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func load() async {
        guard let api = app.api else {
            loadError = "还没有连接 NAS，请先在设置里配置服务器。"
            folders = []
            loading = false
            return
        }
        loading = true
        loadError = nil
        do {
            let r = try await api.panList(panNormalizeDir(path))
            if r.ok == false {
                folders = []
                loadError = "读取目录失败，请检查百度网盘登录状态"
            } else {
                folders = (r.files ?? [])
                    .filter { $0.isDir }
                    .sorted { ($0.name ?? "") < ($1.name ?? "") }
            }
        } catch {
            folders = []
            loadError = error.localizedDescription
        }
        loading = false
    }

    private func go(_ target: String) async {
        let next = panNormalizeDir(target)
        if next == path && !folders.isEmpty { return }
        path = next
        folders = []
        await load()
    }

    private func pickNewFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 50, !name.contains("/"), name != ".", name != ".." else {
            loadError = "文件夹名称不能为空、不能包含 /，且不能超过 50 个字"
            newFolderName = ""
            return
        }
        let target = panJoin(panNormalizeDir(path), name)
        onPick(target)
        dismiss()
    }
}

// MARK: - 路径与提取码辅助

private func panNormalizeDir(_ raw: String) -> String {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty { return "/" }
    if !s.hasPrefix("/") { s = "/" + s }
    while s.contains("//") {
        s = s.replacingOccurrences(of: "//", with: "/")
    }
    if s.count > 1 && s.hasSuffix("/") {
        s.removeLast()
    }
    return s.isEmpty ? "/" : s
}

private func panDirName(_ raw: String) -> String {
    let s = panNormalizeDir(raw)
    if s == "/" { return "根目录" }
    let name = (s as NSString).lastPathComponent
    return name.isEmpty ? "根目录" : name
}

private func panJoin(_ dir: String, _ name: String) -> String {
    let d = panNormalizeDir(dir)
    let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if n.isEmpty { return d }
    return d == "/" ? "/" + n : d + "/" + n
}

private func panParentDir(_ raw: String) -> String {
    let s = panNormalizeDir(raw)
    if s == "/" { return "/" }
    let parent = (s as NSString).deletingLastPathComponent
    return parent.isEmpty ? "/" : panNormalizeDir(parent)
}

private func panExtractPwd(_ text: String) -> String? {
    let patterns = [
        "(?:\\?|&|\\\\?)pwd=([A-Za-z0-9]{4})",
        "提取码[:：]?\\s*([A-Za-z0-9]{4})",
    ]
    let ns = text as NSString
    let full = NSRange(location: 0, length: ns.length)
    for pattern in patterns {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
        if let m = re.firstMatch(in: text, range: full), m.numberOfRanges > 1 {
            return ns.substring(with: m.range(at: 1))
        }
    }
    return nil
}