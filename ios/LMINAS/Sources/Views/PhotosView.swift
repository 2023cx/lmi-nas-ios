import SwiftUI

struct PhotosView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var backup = LmiBackup.shared

    @State private var boot: PhotoBootstrap?
    @State private var items: [Photo] = []
    @State private var total = 0
    @State private var favOnly = false
    @State private var loading = false
    @State private var error: String?
    @State private var viewerIndex: Int?
    @State private var showViewer = false

    private let columns = [GridItem(.flexible(), spacing: 2),
                           GridItem(.flexible(), spacing: 2),
                           GridItem(.flexible(), spacing: 2)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    statBar

                    Picker("", selection: $favOnly) {
                        Text("全部").tag(false)
                        Text("收藏 \(boot?.fav ?? 0)").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: favOnly) { _ in
                        Task { await reload() }
                    }

                    if let error, items.isEmpty {
                        EmptyHint(icon: "photo.on.rectangle.angled", text: error)
                    } else if items.isEmpty && loading {
                        ProgressView("读取相册…").padding(.top, 50)
                    } else if items.isEmpty {
                        EmptyHint(icon: "photo", text: favOnly ? "还没有收藏的照片" : "相册里还没有照片")
                    } else {
                        LazyVGrid(columns: columns, spacing: 2) {
                            ForEach(items) { p in
                                cell(p)
                            }
                        }
                        if items.count < total {
                            ProgressView()
                                .padding(.vertical, 14)
                                .onAppear {
                                    Task { await loadMore() }
                                }
                        }
                    }
                }
                .padding(.bottom, 20)
            }
            .background(Color.lmiBg.ignoresSafeArea())
            .navigationTitle("相册")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink {
                        BackupView()
                    } label: {
                        // 备份在跑时右上角挂个小点，不用进页面也知道还在传
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "icloud.and.arrow.up")
                            if backup.running {
                                Circle()
                                    .fill(Color.lmiBlue)
                                    .frame(width: 6, height: 6)
                                    .offset(x: 5, y: -3)
                            }
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await reload() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .refreshable { await reload() }
            .task {
                if boot == nil { await reload() }
            }
            .fullScreenCover(isPresented: $showViewer) {
                if let idx = viewerIndex {
                    PhotoViewer(photos: items, start: idx)
                        .environmentObject(app)
                }
            }
        }
    }

    private var statBar: some View {
        HStack(spacing: 0) {
            stat("\(boot?.total ?? total)", "照片")
            Divider().frame(height: 22).overlay(Color.lmiLine)
            stat("\(boot?.fav ?? 0)", "收藏")
            Divider().frame(height: 22).overlay(Color.lmiLine)
            stat("\(boot?.albums?.count ?? 0)", "相册")
            Divider().frame(height: 22).overlay(Color.lmiLine)
            stat("\(boot?.gps ?? 0)", "带定位")
        }
        .padding(.vertical, 10)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 12)
    }

    private func stat(_ v: String, _ k: String) -> some View {
        VStack(spacing: 3) {
            Text(v)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundColor(Color.lmiText)
            Text(k)
                .font(.system(size: 11))
                .foregroundColor(Color.lmiMuted)
        }
        .frame(maxWidth: .infinity)
    }

    private func cell(_ p: Photo) -> some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay(
                RemoteImage(url: app.api?.thumbURL(p.id, size: 320))
            )
            .clipped()
            .overlay(alignment: .topTrailing) {
                if p.isFav {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 10))
                        .foregroundColor(.white)
                        .padding(4)
                        .background(Circle().fill(Color.black.opacity(0.35)))
                        .padding(5)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                viewerIndex = items.firstIndex(where: { $0.id == p.id }) ?? 0
                showViewer = true
            }
    }

    // MARK: - 数据

    private func reload() async {
        guard let api = app.api else { return }
        loading = true
        do {
            async let b = api.photoBootstrap()
            async let page = api.photos(offset: 0, limit: 120, fav: favOnly)
            boot = try await b
            let p = try await page
            total = p.total ?? 0
            items = p.items ?? []
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func loadMore() async {
        guard let api = app.api, !loading, items.count < total else { return }
        loading = true
        do {
            let page = try await api.photos(offset: items.count, limit: 120, fav: favOnly)
            let new = page.items ?? []
            let ids = Set(items.map { $0.id })
            items += new.filter { !ids.contains($0.id) }
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}

struct PhotoViewer: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    let photos: [Photo]
    @State private var index: Int
    @State private var favs: Set<Int> = []
    @State private var busy = false

    init(photos: [Photo], start: Int) {
        self.photos = photos
        _index = State(initialValue: start)
        var s = Set<Int>()
        for p in photos where p.isFav { s.insert(p.id) }
        _favs = State(initialValue: s)
    }

    private var current: Photo? {
        guard index >= 0 && index < photos.count else { return nil }
        return photos[index]
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TabView(selection: $index) {
                ForEach(Array(photos.enumerated()), id: \.element.id) { i, p in
                    RemoteImage(url: app.api?.fullPhotoURL(p.id), contentMode: .fit)
                        .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            VStack {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(10)
                            .background(Circle().fill(Color.black.opacity(0.35)))
                    }
                    Spacer()
                    Text("\(index + 1) / \(photos.count)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.white.opacity(0.8))
                    Spacer()
                    Button {
                        Task { await toggleFav() }
                    } label: {
                        Image(systemName: (current.map { favs.contains($0.id) } ?? false) ? "heart.fill" : "heart")
                            .font(.system(size: 16))
                            .foregroundColor((current.map { favs.contains($0.id) } ?? false) ? Color.lmiBad : .white)
                            .padding(10)
                            .background(Circle().fill(Color.black.opacity(0.35)))
                    }
                    .disabled(busy)
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)

                Spacer()

                if let p = current {
                    VStack(spacing: 4) {
                        Text(p.name ?? "")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text([Fmt.date(p.taken),
                              (p.w != nil && p.h != nil) ? "\(p.w!)×\(p.h!)" : nil,
                              (p.cam?.isEmpty == false) ? p.cam : nil,
                              Fmt.bytes(p.size)]
                                .compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.65))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.black.opacity(0.38)))
                    .padding(.bottom, 22)
                }
            }
        }
    }

    private func toggleFav() async {
        guard let api = app.api, let p = current else { return }
        busy = true
        let on = !favs.contains(p.id)
        do {
            _ = try await api.setFav(p.id, on)
            if on { favs.insert(p.id) } else { favs.remove(p.id) }
        } catch {
            // 失败就保持原状，不弹错误打断浏览
        }
        busy = false
    }
}
