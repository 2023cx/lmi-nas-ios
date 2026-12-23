import SwiftUI
import PhotosUI
import Photos
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

private enum GallerySection: Hashable { case library, favorites, albums }
private struct GalleryQuery: Equatable {
    var section: GallerySection = .library
    var album: Int?
    var text = ""
    var recentlyAdded = false
    var showingAlbums: Bool { section == .albums && album == nil }
    var term: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

private struct AlbumTarget: Identifiable {
    let id = UUID()
    let photos: [Int]
}

private struct GalleryPreview: Identifiable {
    let id: Int
    let photos: [Photo]
}

struct PhotosView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var backup = PalBackup.shared
    @State private var boot: PhotoBootstrap?
    @State private var query = GalleryQuery()
    @State private var displayed: GalleryQuery?
    @State private var items: [Photo] = []
    @State private var total = 0
    @State private var offset = 0
    @State private var requestID = UUID()
    @State private var loading = false
    @State private var problem: String?
    @State private var progress: String?
    @State private var notice: String?
    @State private var selecting = false
    @State private var selection = Set<Int>()
    @State private var target: AlbumTarget?
    @State private var editing: PhotoAlbum?
    @State private var name = ""
    @State private var naming = false
    @State private var deleting: PhotoAlbum?
    @State private var removing = false
    @State private var preview: GalleryPreview?
    @State private var showPicker = false
    @State private var picked: [PhotosPickerItem] = []
    @AppStorage("galleryColumns") private var columnCount = 3

    private var albums: [PhotoAlbum] { boot?.albums ?? [] }
    private var currentAlbum: PhotoAlbum? { albums.first { $0.id == query.album } }
    private var busy: Bool { progress != nil }
    private var selectedIDs: [Int] { items.compactMap { selection.contains($0.id) ? $0.id : nil } }

    var body: some View {
        NavigationStack {
            content
                .background(Color.palBg.ignoresSafeArea())
                .navigationTitle(currentAlbum?.name ?? "相册")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { controls }
                .searchable(text: $query.text, prompt: query.showingAlbums ? "搜索相册名称" : "搜索文件名或相机型号")
                .safeAreaInset(edge: .bottom) { if selecting { actions } }
                .disabled(busy)
                .overlay { if let progress { ProgressView(progress).padding(22).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18)) } }
                .refreshable { if !busy { await reload() } }
                .task(id: query) {
                    endSelection()
                    if query.showingAlbums, boot != nil, displayed?.showingAlbums == true {
                        displayed = query
                        return
                    }
                    if !query.term.isEmpty {
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        if Task.isCancelled { return }
                    }
                    await reload()
                }
                .photosPicker(isPresented: $showPicker, selection: $picked, maxSelectionCount: 50,
                              matching: .images, preferredItemEncoding: .current)
                .onChange(of: picked) { batch in
                    guard !batch.isEmpty else { return }
                    picked = []
                    let album = query.album
                    Task { await upload(batch, album: album) }
                }
                .sheet(item: $target) { destination in
                    AlbumDestination(albums: albums, count: destination.photos.count) { id, newName in
                        add(destination.photos, to: id, newName: newName)
                    }
                }
                .fullScreenCover(item: $preview) { start in
                    if let api = app.api {
                        PhotoViewer(photos: start.photos, start: start.id, api: api) { id, on in
                            reflectFavorite(id, on)
                        }
                    }
                }
                .alert(editing == nil ? "新建相册" : "重命名相册", isPresented: $naming) {
                    TextField("相册名称（最多 60 字）", text: $name)
                    Button("取消", role: .cancel) {}
                    Button("保存") { saveName() }.disabled(!validAlbumName(name))
                }
                .alert("删除相册？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { album in
                    Button("取消", role: .cancel) {}
                    Button("删除相册", role: .destructive) { delete(album) }
                } message: { album in
                    Text("将删除“\(album.name ?? "")”及其分享链接，NAS 上的照片原件会保留。")
                }
                .alert("从当前相册移出 \(selection.count) 张照片？", isPresented: $removing) {
                    Button("取消", role: .cancel) {}
                    Button("移出", role: .destructive) { removeSelection() }
                } message: { Text("仅移出当前相册，原件和其他相册均不受影响。") }
                .alert("相册", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                    Button("好", role: .cancel) {}
                } message: { Text(notice ?? "") }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(spacing: 12) {
                if query.album == nil {
                    HStack(spacing: 0) {
                        stat(boot?.total, "照片")
                        Divider().frame(height: 22)
                        stat(boot?.fav, "收藏")
                        Divider().frame(height: 22)
                        stat(albums.count, "相册")
                        Divider().frame(height: 22)
                        stat(boot?.gps, "带定位")
                    }.cardBackground(padding: 12).padding(.horizontal, 14)
                    Picker("浏览范围", selection: Binding(get: { query.section }, set: { section in
                        query = GalleryQuery(section: section, recentlyAdded: query.recentlyAdded)
                    })) {
                        Text("全部").tag(GallerySection.library)
                        Text("收藏").tag(GallerySection.favorites)
                        Text("我的相册").tag(GallerySection.albums)
                    }.pickerStyle(.segmented).padding(.horizontal, 14).disabled(selecting)
                }
                if let problem {
                    Button { Task { await reload() } } label: {
                        Label(problem + " · 点击重试", systemImage: "arrow.clockwise")
                            .font(.footnote).foregroundColor(.palBad).padding(.horizontal)
                    }
                }
                if query.showingAlbums {
                    albumGrid
                } else if displayed != query || (loading && items.isEmpty) {
                    if problem == nil { ProgressView("读取相册…").padding(.top, 45) }
                } else if items.isEmpty {
                    EmptyHint(icon: "photo.on.rectangle", text: emptyText)
                } else {
                    photoGrid
                }
            }.padding(.vertical, 10)
        }.scrollDismissesKeyboard(.immediately)
    }

    private var emptyText: String {
        if !query.term.isEmpty { return "没有匹配的照片，试试文件名或相机型号" }
        if query.album != nil { return "相册里还没有照片。可从“全部”多选加入，或点右上角上传。" }
        return query.section == .favorites ? "还没有收藏，长按照片即可收藏" : "暂无照片，可从右上角上传或开启备份"
    }

    private func stat(_ value: Int?, _ title: String) -> some View {
        VStack(spacing: 4) {
            Text(String(value ?? 0)).font(.system(size: 18, weight: .semibold, design: .rounded))
            Text(title).font(.caption).foregroundColor(.palMuted)
        }.frame(maxWidth: .infinity)
    }

    @ToolbarContentBuilder private var controls: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            if selecting {
                Button(selection.count == items.count ? "清空" : "选已加载") {
                    selection = selection.count == items.count ? [] : Set(items.map(\.id))
                }
            } else if query.album != nil {
                Button { openAlbum(nil) } label: { Label("我的相册", systemImage: "chevron.left") }
            } else {
                NavigationLink { BackupView() } label: {
                    Image(systemName: "icloud.and.arrow.up")
                        .overlay(alignment: .topTrailing) {
                            if backup.running { Circle().fill(Color.palBlue).frame(width: 7, height: 7).offset(x: 5, y: -3) }
                        }
                }.accessibilityLabel("照片备份")
            }
        }
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            if selecting {
                Button("取消") { endSelection() }
            } else {
                if !query.showingAlbums {
                    Button("选择") { selecting = true }.disabled(items.isEmpty || displayed != query)
                }
                Menu {
                    if query.section != .favorites && !query.showingAlbums {
                        Button { showPicker = true } label: {
                            Label(query.album == nil ? "从手机上传" : "上传至当前相册", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button { edit(nil) } label: { Label("新建相册", systemImage: "folder.badge.plus") }
                    if let album = currentAlbum { albumOptions(album) }
                    if !query.showingAlbums {
                        Picker("排序", selection: $query.recentlyAdded) {
                            Text("拍摄时间优先").tag(false)
                            Text("最近加入优先").tag(true)
                        }
                        Picker("每行照片", selection: $columnCount) {
                            ForEach([2, 3, 4, 5], id: \.self) { Text("\($0) 列").tag($0) }
                        }
                    }
                    Button { Task { await reload() } } label: { Label("刷新", systemImage: "arrow.clockwise") }
                } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("更多相册操作")
            }
        }
    }

    private var albumGrid: some View {
        let filtered = albums.filter { query.term.isEmpty || ($0.name ?? "").localizedCaseInsensitiveContains(query.term) }
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 138, maximum: 235), spacing: 14)], spacing: 18) {
            Button { edit(nil) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    RoundedRectangle(cornerRadius: 16).fill(Color.palBlue.opacity(0.09)).aspectRatio(1, contentMode: .fit)
                        .overlay { Image(systemName: "plus").font(.largeTitle) }
                    Text("新建相册").font(.headline)
                    Text("整理 NAS 照片").font(.caption).foregroundColor(.palMuted)
                }
            }
            ForEach(filtered) { album in
                Button { openAlbum(album.id) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Color.white.aspectRatio(1, contentMode: .fit).overlay {
                            if let cover = album.cover { RemoteImage(url: app.api?.thumbURL(cover)) }
                            else { Image(systemName: "rectangle.stack").font(.largeTitle).foregroundColor(.palMuted) }
                        }.clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        Text(album.name ?? "未命名").foregroundColor(.palText).font(.headline).lineLimit(1)
                        Text("\(album.cnt ?? 0) 张").font(.caption).foregroundColor(.palMuted)
                    }.contentShape(Rectangle())
                }.buttonStyle(CardButtonStyle()).contextMenu { albumOptions(album) }
            }
        }.padding(.horizontal, 15)
    }

    @ViewBuilder private func albumOptions(_ album: PhotoAlbum) -> some View {
        Button { edit(album) } label: { Label("重命名", systemImage: "pencil") }
        Button(role: .destructive) { deleting = album } label: { Label("删除相册", systemImage: "trash") }
    }

    private var photoGrid: some View {
        VStack(spacing: 8) {
            HStack {
                Text("\(total) 张")
                Spacer()
                Text(query.recentlyAdded ? "最近加入" : "拍摄时间")
            }.font(.caption).foregroundColor(.palMuted).padding(.horizontal, 16)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: min(5, max(2, columnCount))), spacing: 2) {
                ForEach(items) { photo in cell(photo) }
                if offset < total && problem == nil {
                    ProgressView().padding().id(offset).onAppear { Task { await more() } }
                }
            }
        }
    }

    private func cell(_ photo: Photo) -> some View {
        let checked = selection.contains(photo.id)
        return Button {
            if selecting {
                if checked { selection.remove(photo.id) } else { selection.insert(photo.id) }
            } else { preview = GalleryPreview(id: photo.id, photos: items) }
        } label: {
            Color.clear.aspectRatio(1, contentMode: .fit)
                .overlay { RemoteImage(url: app.api?.thumbURL(photo.id)) }
                .clipped()
                .overlay(checked ? Color.palBlue.opacity(0.22) : Color.clear)
                .overlay(alignment: .topTrailing) {
                    if selecting {
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                            .symbolRenderingMode(.palette).foregroundStyle(.white, Color.palBlue)
                            .font(.title3).shadow(radius: 2).padding(6)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if photo.isFav { Image(systemName: "heart.fill").foregroundColor(.white).font(.caption).shadow(radius: 2).padding(6) }
                }.contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(photo.name ?? "照片")
            .accessibilityValue(checked ? "已选择" : (photo.isFav ? "已收藏" : ""))
            .contextMenu {
                if !selecting {
                    Button { selecting = true; selection = [photo.id] } label: { Label("选择", systemImage: "checkmark.circle") }
                    Button { favorites([photo.id], on: !photo.isFav) } label: {
                        Label(photo.isFav ? "取消收藏" : "收藏", systemImage: photo.isFav ? "heart.slash" : "heart")
                    }
                    Button { target = AlbumTarget(photos: [photo.id]) } label: { Label("加入相册", systemImage: "folder.badge.plus") }
                }
            }
    }

    private var actions: some View {
        HStack {
            Text("已选 \(selection.count) 张").font(.subheadline).monospacedDigit()
            Spacer()
            Group {
                Button("加入相册") { target = AlbumTarget(photos: selectedIDs) }
                Menu {
                    Button("收藏") { favorites(selectedIDs, on: true) }
                    Button("取消收藏") { favorites(selectedIDs, on: false) }
                    Button("保存原图到手机") { saveSelected() }
                    if currentAlbum != nil {
                        Button("从相册移出", role: .destructive) { removing = true }
                    }
                } label: { Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44) }
                .accessibilityLabel("更多批量操作")
            }.disabled(selection.isEmpty || displayed != query)
        }.padding(.horizontal, 16).padding(.vertical, 4).background(.regularMaterial)
    }

    // A filter change invalidates older responses, including an outstanding next page.
    @MainActor private func reload() async {
        guard let api = app.api else { return }
        let token = UUID(), scope = query
        requestID = token
        loading = true
        problem = nil
        defer { if requestID == token { loading = false } }
        do {
            let summary = try await api.photoBootstrap()
            guard token == requestID, scope == query, !Task.isCancelled else { return }
            boot = summary
            if let id = scope.album, !albums.contains(where: { $0.id == id }) {
                openAlbum(nil)
                return
            }
            if scope.showingAlbums {
                items = []; total = 0; offset = 0
            } else {
                let page = try await fetch(api, scope, 0)
                guard token == requestID, scope == query, !Task.isCancelled else { return }
                items = page.items ?? []
                offset = items.count
                total = page.total ?? offset
                selection.formIntersection(items.map(\.id))
            }
            displayed = scope
        } catch {
            if requestID == token, scope == query, !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    private func fetch(_ api: PalAPI, _ scope: GalleryQuery, _ start: Int) async throws -> PhotoList {
        try await api.photos(offset: start, album: scope.album, fav: scope.section == .favorites,
                             q: scope.term, recentlyAdded: scope.recentlyAdded)
    }

    @MainActor private func more() async {
        guard let api = app.api, !loading, !busy, offset < total, displayed == query else { return }
        let token = requestID, scope = query
        loading = true
        defer { if token == requestID { loading = false } }
        do {
            let page = try await fetch(api, scope, offset)
            guard token == requestID, scope == query else { return }
            let rows = page.items ?? []
            var seen = Set(items.map(\.id))
            items += rows.filter { seen.insert($0.id).inserted }
            offset += rows.count
            total = rows.isEmpty ? offset : (page.total ?? total)
        } catch {
            if token == requestID, scope == query { problem = error.localizedDescription }
        }
    }

    private func endSelection() { selecting = false; selection.removeAll() }
    private func openAlbum(_ id: Int?) { query = GalleryQuery(section: .albums, album: id, recentlyAdded: query.recentlyAdded) }
    private func edit(_ album: PhotoAlbum?) { editing = album; name = album?.name ?? ""; naming = true }

    private func saveName() {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines), id = editing?.id
        guard validAlbumName(title) else { return }
        perform("正在保存相册") { api in
            if let id { try await api.renameAlbum(id, name: title) }
            else { let created = try await api.createAlbum(title); openAlbum(created) }
            return nil
        }
    }

    private func delete(_ album: PhotoAlbum) {
        perform("正在删除相册") { api in
            try await api.deleteAlbum(album.id)
            if query.album == album.id { openAlbum(nil) }
            return nil
        }
    }

    private func add(_ ids: [Int], to existing: Int?, newName: String) {
        perform("正在加入相册") { api in
            let id: Int
            if let existing { id = existing } else { id = try await api.createAlbum(newName) }
            try await api.assignPhotos(ids, album: id)
            return "已加入相册，重复的照片不会重复添加。"
        }
    }

    private func removeSelection() {
        guard let id = currentAlbum?.id else { return }
        let ids = selectedIDs
        perform("正在移出") { api in
            try await api.assignPhotos(ids, album: id, remove: true)
            return nil
        }
    }

    private func reflectFavorite(_ id: Int, _ on: Bool) {
        if let index = items.firstIndex(where: { $0.id == id }) {
            guard items[index].isFav != on else { return }
            items[index].fav = on
        }
        if let count = boot?.fav { boot?.fav = max(0, count + (on ? 1 : -1)) }
        if query.section == .favorites {
            if on { Task { await reload() } }
            else {
                items.removeAll { $0.id == id }; offset = max(0, offset - 1); total = max(0, total - 1)
                if items.isEmpty && total > 0 { Task { await reload() } }
            }
        }
    }

    private func favorites(_ ids: [Int], on: Bool) {
        let changed = Set(items.filter { $0.isFav != on }.map(\.id)).intersection(ids).sorted()
        perform("正在更新收藏") { api in
            var failed = 0
            for (i, id) in changed.enumerated() {
                progress = "更新收藏 \(i + 1) / \(changed.count)"
                do { try await api.setFav(id, on) } catch { failed += 1 }
            }
            return failed == 0 ? nil : "已更新 \(changed.count - failed) 张，失败 \(failed) 张。"
        }
    }

    private func saveSelected() {
        let photos = items.filter { selection.contains($0.id) }
        perform("正在请求保存权限", refresh: false) { api in
            try await PhotoTransfer.authorize()
            var failed = 0
            for (i, photo) in photos.enumerated() {
                progress = "保存原图 \(i + 1) / \(photos.count)"
                do { try await PhotoTransfer.save(photo, api: api) } catch { failed += 1 }
            }
            return "已保存 \(photos.count - failed) 张，失败 \(failed) 张。"
        }
    }

    private func upload(_ batch: [PhotosPickerItem], album: Int?) async {
        perform("正在准备照片") { api in
            var duplicates = 0, failed = 0, ids = Set<Int>()
            var lastError = ""
            for (i, item) in batch.enumerated() {
                progress = "正在上传 \(i + 1) / \(batch.count)"
                do {
                    let result = try await PhotoTransfer.upload(item, api: api)
                    if result.dup == true { duplicates += 1 }
                    if let id = result.id { ids.insert(id) }
                } catch { failed += 1; lastError = error.localizedDescription }
            }
            // Duplicate uploads return before the server handles X-Album; link both paths explicitly.
            let summary = "新增 \(batch.count - failed - duplicates) 张，已有 \(duplicates) 张，失败 \(failed) 张。"
            if let album, !ids.isEmpty {
                do { try await api.assignPhotos(Array(ids), album: album) }
                catch { return summary + "\n加入相册未完成：" + error.localizedDescription }
            }
            return lastError.isEmpty ? summary : summary + "\n" + lastError
        }
    }

    private func perform(_ label: String, refresh: Bool = true,
                         operation: @escaping @MainActor (PalAPI) async throws -> String?) {
        guard !busy, let api = app.api else { return }
        progress = label
        let initial = query
        Task { @MainActor in
            defer { progress = nil }
            do {
                let message = try await operation(api)
                endSelection()
                if refresh && initial == query { await reload() }
                notice = message
            } catch {
                notice = error.localizedDescription
                if refresh { await reload() }
            }
        }
    }
}

private func validAlbumName(_ raw: String) -> Bool {
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return !name.isEmpty && name.unicodeScalars.count <= 60
}

private struct AlbumDestination: View {
    @Environment(\.dismiss) private var dismiss
    let albums: [PhotoAlbum]
    let count: Int
    let choose: (Int?, String) -> Void
    @State private var name = ""
    var body: some View {
        NavigationStack {
            List {
                Section("新建并加入") {
                    TextField("相册名称（最多 60 字）", text: $name)
                    Button("创建并加入") { finish(nil) }.disabled(!validAlbumName(name))
                }
                Section("已有相册") {
                    ForEach(albums) { album in
                        Button { finish(album.id) } label: {
                            HStack {
                                Label(album.name ?? "未命名", systemImage: "rectangle.stack")
                                Spacer()
                                Text("\(album.cnt ?? 0) 张").foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("将 \(count) 张照片加入相册")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
    private func finish(_ id: Int?) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        dismiss()
        choose(id, title)
    }
}

private enum PhotoTransfer {
    static func authorize() async throws {
        let result = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard result == .authorized || result == .limited else { throw PalError("请在系统设置中允许 掌纳思 添加照片。") }
    }

    static func save(_ photo: Photo, api: PalAPI) async throws {
        let data = try await api.originalPhoto(photo)
        guard CGImageSourceCreateWithData(data as CFData, nil) != nil else { throw PalError("无法识别原图格式") }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = photo.name
            request.addResource(with: .photo, data: data, options: options)
        }
    }

    static func upload(_ item: PhotosPickerItem, api: PalAPI) async throws -> AlbumWriteResult {
        guard let data = try await item.loadTransferable(type: Data.self),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let uti = CGImageSourceGetType(source), let ext = UTType(uti as String)?.preferredFilenameExtension,
              ["heic", "heif", "jpeg", "jpg", "png", "gif", "webp", "tif", "tiff", "bmp"].contains(ext.lowercased())
        else { throw PalError("无法读取照片，或格式不受 NAS 支持") }
        let digest = Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let name = "IMG_\(digest.prefix(16)).\(ext)"
        return try await api.uploadPhoto(data, name: name, digest: digest)
    }
}

private struct PhotoViewer: View {
    @Environment(\.dismiss) private var dismiss
    let api: PalAPI
    let changed: (Int, Bool) -> Void
    @State private var photos: [Photo]
    @State private var index: Int
    @State private var busy = false
    @State private var message: String?
    @State private var detail: Photo?

    init(photos: [Photo], start: Int, api: PalAPI, changed: @escaping (Int, Bool) -> Void) {
        self.api = api
        self.changed = changed
        _photos = State(initialValue: photos)
        _index = State(initialValue: photos.firstIndex(where: { $0.id == start }) ?? 0)
    }

    var body: some View {
        let photo = photos[index]
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(Array(photos.enumerated()), id: \.element.id) { i, item in
                    PhotoPage(url: api.fullPhotoURL(item.id)).tag(i)
                }
            }.tabViewStyle(.page(indexDisplayMode: .never))
            VStack(spacing: 0) {
                HStack {
                    Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }.accessibilityLabel("关闭")
                    Spacer()
                    Text("\(index + 1) / \(photos.count)").font(.subheadline).monospacedDigit()
                    Spacer()
                    Button { favorite(photo) } label: {
                        Image(systemName: photo.isFav ? "heart.fill" : "heart").foregroundColor(photo.isFav ? .pink : .white).frame(width: 44, height: 44)
                    }.accessibilityLabel(photo.isFav ? "取消收藏" : "收藏")
                }.padding(.horizontal, 12).background(Color.black.opacity(0.55))
                Spacer()
                VStack(spacing: 6) {
                    Text(photo.name ?? "").lineLimit(1).font(.subheadline)
                    Text([Fmt.date(photo.taken), photo.cam ?? "", Fmt.bytes(photo.size)].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundColor(.white.opacity(0.8))
                    HStack(spacing: 30) {
                        Button { detail = photo } label: { Label("详情", systemImage: "info.circle") }
                        Button { save(photo) } label: { Label("保存原图", systemImage: "square.and.arrow.down") }
                    }.font(.subheadline).frame(minHeight: 44)
                }.padding(.horizontal, 16).padding(.top, 10).frame(maxWidth: .infinity).background(Color.black.opacity(0.65))
            }.foregroundColor(.white).disabled(busy)
            if busy { ProgressView().tint(.white).padding(18).background(.black.opacity(0.65), in: Circle()) }
        }
        .sheet(item: $detail) { PhotoInfo(photo: $0, api: api) }
        .alert("相册", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    private func favorite(_ photo: Photo) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await api.setFav(photo.id, !photo.isFav)
                if let i = photos.firstIndex(where: { $0.id == photo.id }) { photos[i].fav = !photo.isFav }
                changed(photo.id, !photo.isFav)
            } catch { message = error.localizedDescription }
        }
    }

    private func save(_ photo: Photo) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await PhotoTransfer.authorize()
                try await PhotoTransfer.save(photo, api: api)
                message = "已保存原图到手机相册"
            } catch { message = error.localizedDescription }
        }
    }
}

private struct PhotoPage: View {
    let url: URL?
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0
    var body: some View {
        ZStack {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else if failed { Button("载入失败，点击重试") { attempt += 1 }.foregroundColor(.white) }
            else { ProgressView().tint(.white) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: attempt) {
            failed = false
            guard let url else { failed = true; return }
            let loaded = await ImageCache.shared.load(url)
            if !Task.isCancelled { image = loaded; failed = loaded == nil }
        }
    }
}

private struct PhotoInfo: View {
    let photo: Photo
    let api: PalAPI
    @Environment(\.dismiss) private var dismiss
    @State private var detail: PhotoDetail?
    @State private var errorText: String?
    var body: some View {
        let p = detail?.photo ?? photo
        NavigationStack {
            List {
                Section("文件") {
                    LabeledContent("名称", value: p.name ?? "—")
                    LabeledContent("路径", value: p.rel ?? "—")
                    LabeledContent("大小", value: Fmt.bytes(p.size))
                    if let w = p.w, let h = p.h { LabeledContent("尺寸", value: "\(w) × \(h)") }
                }
                Section("拍摄信息") {
                    LabeledContent("时间", value: Fmt.date(p.taken))
                    if let cam = p.cam, !cam.isEmpty { LabeledContent("相机", value: cam) }
                    LabeledContent("定位信息", value: p.lat != nil && p.lon != nil ? "有" : "无")
                }
                Section("所属相册") {
                    if let detail {
                        if detail.albums.isEmpty { Text("未加入相册").foregroundColor(.secondary) }
                        ForEach(detail.albums) { Text($0.name ?? "未命名") }
                    } else if let errorText { Text(errorText).foregroundColor(.palBad) }
                    else { ProgressView() }
                }
            }
            .textSelection(.enabled)
            .navigationTitle("照片详情").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task {
                do { detail = try await api.photoDetail(photo.id) }
                catch { errorText = error.localizedDescription }
            }
        }
    }
}
