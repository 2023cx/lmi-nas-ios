import SwiftUI

// MARK: - Docker 原生管理页（替代 WebView）

private struct DockerConfirm: Identifiable {
    let id = UUID()
    let kind: String          // "remove" / "rmi"
    let target: String
    let title: String
    let message: String
    let actionTitle: String
}

private enum DockerModal: Identifiable {
    case create
    case logs(name: String, text: String)

    var id: String {
        switch self {
        case .create: return "create"
        case .logs(let name, _): return "logs-" + name
        }
    }
}

private func dockerErrText(_ e: Error) -> String {
    if let le = e as? PalError { return le.message }
    return e.localizedDescription
}

private func dockerLastLine(_ s: String) -> String {
    let lines = s.replacingOccurrences(of: "\r", with: "\n").split(separator: "\n")
    for l in lines.reversed() {
        let t = l.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { return String(t.suffix(160)) }
    }
    return ""
}

struct DockerView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var status: DockerStatus?
    @State private var containers: [DockerContainerInfo] = []
    @State private var images: [String] = []
    @State private var loadError: String?
    @State private var flash: String?

    @State private var registry = ""
    @State private var defaultRegistry = ""
    @State private var registryDirty = false
    @State private var registrySaving = false

    @State private var pullImage = ""
    @State private var pullText = ""
    @State private var pulling = false

    @State private var modal: DockerModal?
    @State private var confirm: DockerConfirm?
    @State private var acting = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if let loadError { errorBanner(loadError) }
                    if let flash { flashBanner(flash) }
                    statusCard
                    registryCard
                    pullCard
                    containersCard
                    imagesCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 28)
            }
            .background(Color.palBg.ignoresSafeArea())
            .navigationTitle("Docker")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await load(force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .sheet(item: $modal) { m in
                switch m {
                case .create:
                    DockerCreateSheet(images: images) {
                        modal = nil
                        Task { await load(force: true) }
                    }
                    .environmentObject(app)
                case .logs(let name, let text):
                    DockerLogSheet(name: name, log: text)
                }
            }
            .alert(confirm?.title ?? "确认",
                   isPresented: Binding(get: { confirm != nil },
                                        set: { if !$0 { confirm = nil } })
            ) {
                Button(confirm?.actionTitle ?? "删除", role: .destructive) {
                    let c = confirm
                    confirm = nil
                    if let c { Task { await runConfirm(c) } }
                }
                Button("取消", role: .cancel) { confirm = nil }
            } message: {
                Text(confirm?.message ?? "")
            }
            .task {
                await load(force: true)
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    if !pulling && !acting { await load(force: false) }
                }
            }
        }
    }

    // MARK: - 卡片

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text("Docker 引擎")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Color.palText)
                if let s = status {
                    Text("\(s.engine ?? "udocker") \(s.version ?? "")")
                        .font(.system(size: 12))
                        .foregroundColor(Color.palMuted)
                }
                Spacer(minLength: 0)
            }
            if let s = status {
                HStack(spacing: 7) {
                    pill("\(s.running ?? 0) 个运行中", color: .palOk)
                    pill("\(s.containers ?? 0) 个容器", color: .palMuted)
                    pill("\(s.images ?? 0) 个镜像", color: .palMuted)
                }
                Text("镜像占用 \(Fmt.bytes(s.disk_used)) · 数据盘剩余 \(Fmt.bytes(s.home?.free))")
                    .font(.system(size: 11.5))
                    .foregroundColor(Color.palMuted)
                Text("数据目录 \(s.data_dir ?? "—") · 镜像源 \(s.registry ?? "—")")
                    .font(.system(size: 11))
                    .foregroundColor(Color.palMuted)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = s.note, !note.isEmpty {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundColor(Color.palMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("读取状态…").font(.system(size: 12)).foregroundColor(Color.palMuted)
                }
            }
        }
        .cardBackground()
    }

    private var registryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("镜像源")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(Color.palText)
            HStack(spacing: 8) {
                TextField("https://docker.m.daocloud.io", text: registryBinding)
                    .font(.system(size: 13))
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .keyboardType(.URL)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.palField))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.palLine, lineWidth: 0.5))
                Button(registrySaving ? "保存中…" : "保存") {
                    Task { await saveRegistry(registry) }
                }
                .font(.system(size: 12.5, weight: .medium))
                .disabled(registrySaving || registry.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Button("恢复默认镜像源") {
                Task { await saveRegistry(defaultRegistry) }
            }
            .font(.system(size: 12))
            .disabled(registrySaving || defaultRegistry.isEmpty)
            Text("拉取镜像时使用该地址，需支持 Docker Registry HTTP API v2 且可匿名拉取；部分公共源有白名单限制（返回 403 时换源或换镜像）。")
                .font(.system(size: 11))
                .foregroundColor(Color.palMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .cardBackground()
    }

    private var pullCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("拉取镜像")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(Color.palText)
            HStack(spacing: 8) {
                TextField("镜像名，如 whyour/qinglong:latest", text: $pullImage)
                    .font(.system(size: 13))
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.palField))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.palLine, lineWidth: 0.5))
                Button(pulling ? "拉取中…" : "拉取") {
                    Task { await pull() }
                }
                .font(.system(size: 12.5, weight: .medium))
                .disabled(pulling || pullImage.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !pullText.isEmpty {
                Text(pullText)
                    .font(.system(size: 11.5))
                    .foregroundColor(Color.palMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cardBackground()
    }

    private var containersCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("容器（\(containers.count)）")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Color.palText)
                Spacer(minLength: 0)
                Button {
                    modal = .create
                } label: {
                    Label("新建", systemImage: "plus")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundColor(Color.palBlue)
            }
            if containers.isEmpty {
                Text("还没有容器，点右上角「新建」创建并运行一个。")
                    .font(.system(size: 12))
                    .foregroundColor(Color.palMuted)
            } else {
                ForEach(containers) { c in containerRow(c) }
            }
        }
        .cardBackground()
    }

    private func containerRow(_ c: DockerContainerInfo) -> some View {
        let run = c.running ?? false
        let meta = metaText(c)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Text(c.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color.palText)
                    .lineLimit(1)
                pill(run ? "运行中" : "已停止", color: run ? .palOk : .palMuted)
                Spacer(minLength: 4)
                Text(c.image ?? "")
                    .font(.system(size: 11))
                    .foregroundColor(Color.palMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if !meta.isEmpty {
                Text(meta)
                    .font(.system(size: 11))
                    .foregroundColor(Color.palMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 7) {
                if run {
                    smallBtn("停止") { Task { await doAction("stop", c.name, "已停止") } }
                    smallBtn("重启") { Task { await doAction("restart", c.name, "已重启") } }
                } else {
                    smallBtn("启动", primary: true) { Task { await doAction("start", c.name, "已启动") } }
                }
                smallBtn("日志") { Task { await showLogs(c.name) } }
                Spacer(minLength: 0)
                smallBtn("删除", danger: true) {
                    confirm = DockerConfirm(kind: "remove", target: c.name,
                                            title: "删除容器",
                                            message: "删除容器「\(c.name)」？容器里的临时数据会一起删掉。",
                                            actionTitle: "删除")
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(Color.palField.opacity(0.55)))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
            .stroke(Color.palLine, lineWidth: 0.5))
    }

    private var imagesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("镜像（\(images.count)）")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(Color.palText)
            if images.isEmpty {
                Text("还没有镜像，先在上面拉取一个。")
                    .font(.system(size: 12))
                    .foregroundColor(Color.palMuted)
            } else {
                ForEach(images, id: \.self) { img in
                    HStack(spacing: 8) {
                        Text(img)
                            .font(.system(size: 12.5))
                            .foregroundColor(Color.palText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 6)
                        smallBtn("删除", danger: true) {
                            confirm = DockerConfirm(kind: "rmi", target: img,
                                                    title: "删除镜像",
                                                    message: "删除镜像「\(img)」？",
                                                    actionTitle: "删除")
                        }
                    }
                    .padding(11)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.palField.opacity(0.55)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.palLine, lineWidth: 0.5))
                }
            }
        }
        .cardBackground()
    }

    // MARK: - 小部件

    private var registryBinding: Binding<String> {
        Binding(get: { registry }, set: { v in
            registry = v
            if v != (status?.registry ?? "") { registryDirty = true }
        })
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.11)))
    }

    private func smallBtn(_ title: String, primary: Bool = false, danger: Bool = false,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(primary ? .white : (danger ? .palBad : .palText))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(primary ? Color.palBlue : Color.white))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(primary ? Color.clear
                            : (danger ? Color.palBad.opacity(0.35) : Color.palLine),
                            lineWidth: 0.6))
        }
        .buttonStyle(.plain)
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(Color.palBad)
                .font(.system(size: 12))
            Text(text)
                .font(.system(size: 12.5))
                .foregroundColor(Color.palBad)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.palBad.opacity(0.08)))
    }

    private func flashBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(Color.palOk)
                .font(.system(size: 12))
            Text(text)
                .font(.system(size: 12.5))
                .foregroundColor(Color.palOk)
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.palOk.opacity(0.08)))
    }

    private func metaText(_ c: DockerContainerInfo) -> String {
        var bits: [String] = []
        if let p = c.ports, !p.isEmpty { bits.append("端口 " + p.joined(separator: ", ")) }
        if let v = c.volumes, !v.isEmpty { bits.append("挂载 " + v.joined(separator: ", ")) }
        if let cmd = c.cmd, !cmd.isEmpty { bits.append("命令 " + cmd.joined(separator: " ")) }
        let run = c.running ?? false
        let pid = c.pid ?? 0
        bits.append("PID " + (run && pid > 0 ? String(pid) : "-"))
        return bits.joined(separator: " · ")
    }

    // MARK: - 动作

    @MainActor private func flashMsg(_ s: String) {
        flash = s
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if flash == s { flash = nil }
        }
    }

    @MainActor private func load(force: Bool) async {
        guard let api = app.api else { return }
        do {
            async let s0 = api.dockerStatus()
            async let c0 = api.dockerContainers()
            async let i0 = api.dockerImages()
            let (s, c, i) = try await (s0, c0, i0)
            status = s
            containers = c
            images = i
            loadError = nil
            if !registryDirty { registry = s.registry ?? "" }
            if let d = s.default_registry, !d.isEmpty { defaultRegistry = d }
            if defaultRegistry.isEmpty { defaultRegistry = "https://docker.m.daocloud.io" }
        } catch {
            if force || status == nil { loadError = dockerErrText(error) }
        }
    }

    @MainActor private func saveRegistry(_ value: String) async {
        guard let api = app.api else { return }
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty else {
            loadError = "先填镜像源地址"
            return
        }
        registrySaving = true
        defer { registrySaving = false }
        do {
            let reg = try await api.dockerSetRegistry(v)
            registry = reg
            registryDirty = false
            loadError = nil
            flashMsg("镜像源已保存")
            await load(force: true)
        } catch {
            loadError = dockerErrText(error)
        }
    }

    @MainActor private func pull() async {
        guard let api = app.api else { return }
        let image = pullImage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !image.isEmpty else {
            loadError = "先填镜像名，例如 whyour/qinglong:latest"
            return
        }
        guard !pulling else { return }
        pulling = true
        pullText = "开始拉取 \(image) …"
        defer { pulling = false }
        do {
            let jid = try await api.dockerPull(image)
            if jid.isEmpty {
                pullText = "拉取失败：服务端没有返回任务 ID"
                return
            }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard let job = try await api.dockerTask(jid) else { continue }
                if job.done == true {
                    if job.ok == true {
                        pullText = "拉取完成：\(image)"
                        pullImage = ""
                        flashMsg("镜像拉取完成")
                        await load(force: true)
                    } else {
                        let e = (job.error ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        pullText = "拉取失败：" + (e.isEmpty ? "未知错误" : String(e.suffix(300)))
                    }
                    break
                }
                pullText = "拉取中… " + dockerLastLine(job.log ?? "")
            }
        } catch {
            pullText = "拉取失败：" + dockerErrText(error)
        }
    }

    @MainActor private func doAction(_ action: String, _ name: String, _ done: String) async {
        guard let api = app.api else { return }
        acting = true
        defer { acting = false }
        do {
            try await api.dockerAction(action, name: name)
            loadError = nil
            flashMsg(done)
            await load(force: true)
        } catch {
            loadError = dockerErrText(error)
        }
    }

    @MainActor private func showLogs(_ name: String) async {
        guard let api = app.api else { return }
        do {
            let log = try await api.dockerLogs(name)
            modal = .logs(name: name, text: log.isEmpty ? "（暂无日志）" : log)
        } catch {
            loadError = dockerErrText(error)
        }
    }

    @MainActor private func runConfirm(_ c: DockerConfirm) async {
        guard let api = app.api else { return }
        acting = true
        defer { acting = false }
        do {
            if c.kind == "rmi" {
                try await api.dockerRmi(c.target)
                flashMsg("镜像已删除")
            } else {
                try await api.dockerAction("remove", name: c.target)
                flashMsg("已删除")
            }
            loadError = nil
            await load(force: true)
        } catch {
            loadError = dockerErrText(error)
        }
    }
}

// MARK: - 新建容器表单

private struct DockerCreateSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    let images: [String]
    let onDone: () -> Void

    @State private var name = ""
    @State private var image = ""
    @State private var ports = ""
    @State private var volumes = ""
    @State private var env = ""
    @State private var workdir = ""
    @State private var cmd = ""
    @State private var busy = false
    @State private var formError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("容器名，如 qinglong", text: $name)
                    TextField("镜像，如 whyour/qinglong:latest", text: $image)
                    if !images.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 7) {
                                ForEach(images, id: \.self) { img in
                                    Button {
                                        image = img
                                    } label: {
                                        Text(img)
                                            .font(.system(size: 11.5))
                                            .foregroundColor(Color.palBlue)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 5)
                                            .background(Capsule().fill(Color.palBlue.opacity(0.10)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                Section("运行参数（可选）") {
                    TextField("端口映射，如 5700:5700", text: $ports)
                    TextField("挂载，如 /home/data/qinglong:/ql/data", text: $volumes)
                    TextField("环境变量，如 TZ=Asia/Shanghai", text: $env)
                    TextField("工作目录，如 /app", text: $workdir)
                    TextField("启动命令，留空用镜像默认", text: $cmd)
                }
                if let formError {
                    Section {
                        Text(formError)
                            .font(.system(size: 12.5))
                            .foregroundColor(Color.palBad)
                    }
                }
                Section {
                    Button(busy ? "创建中…" : "创建并运行") {
                        Task { await submit() }
                    }
                    .disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty
                              || image.trimmingCharacters(in: .whitespaces).isEmpty)
                } footer: {
                    Text("容器与宿主机共用网络，容器端口要映射到不同主机端口；挂载目录只允许 /home 或 /tmp 下。")
                        .font(.system(size: 11))
                }
            }
            .textInputAutocapitalization(.never)
            .disableAutocorrection(true)
            .navigationTitle("新建容器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    @MainActor private func submit() async {
        guard let api = app.api else { return }
        busy = true
        defer { busy = false }
        do {
            try await api.dockerRun(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                image: image.trimmingCharacters(in: .whitespacesAndNewlines),
                ports: ports, volumes: volumes, env: env, workdir: workdir, cmd: cmd)
            onDone()
            dismiss()
        } catch {
            formError = dockerErrText(error)
        }
    }
}

// MARK: - 日志弹层

private struct DockerLogSheet: View {
    let name: String
    let log: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(log)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(Color.palText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .textSelection(.enabled)
            }
            .background(Color.palBg.ignoresSafeArea())
            .navigationTitle("日志 · \(name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
