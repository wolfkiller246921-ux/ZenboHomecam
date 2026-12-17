import SwiftUI
import UIKit

/// 第五个页签：放不参与通话、也不属于播放器的三件事 —— 相册、技能、家长监护。
///
/// 刻意做成"入口页 + 二级页"而不是继续往设置里塞：
/// 设置页已经三十多个控件，再加三个入口只会更难找。
struct MoreTab: View {
    @EnvironmentObject private var robot: RobotService
    @EnvironmentObject private var homecam: HomecamModel
    @EnvironmentObject private var more: MoreService

    @State private var showMap = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        AlbumView()
                    } label: {
                        entry(
                            "photo.on.rectangle.angled",
                            .pink,
                            "相册",
                            "机器人拍的照片和录像，可以存到手机"
                        )
                    }
                    NavigationLink {
                        SkillsView()
                    } label: {
                        entry(
                            "sparkles",
                            .purple,
                            "技能",
                            "讲故事、跟着我、闹钟、音量亮度…"
                        )
                    }
                    // 【0.6.34】互动页：灯效/表情/动作/状态/日报的按键入口。
                    NavigationLink {
                        PlaygroundView()
                    } label: {
                        entry(
                            "hand.tap.fill",
                            .indigo,
                            "互动",
                            "灯效、表情、动作、状态与家庭日报，一键调用"
                        )
                    }
                    // 【0.6.35】家人人脸库管理页（官方本地人脸库，不上云）。
                    NavigationLink {
                        FamilyFacesView()
                    } label: {
                        entry(
                            "person.2.fill",
                            .pink,
                            "家人人脸",
                            "录入家人、查看人脸库（存机器人本地）"
                        )
                    }
                    NavigationLink {
                        ParentalView()
                    } label: {
                        entry(
                            "figure.and.child.holdinghands",
                            .orange,
                            "家长监护",
                            "限制使用时长，到点自动锁定"
                        )
                    }
                    // 【2026-12-17】两个入口改名避免歧义：
                    //   旧页（MapSheet）只看快照与位姿，不能建图；建图走下面 SlamView 官方流程。
                    Button {
                        showMap = true
                    } label: {
                        entry(
                            "map",
                            .teal,
                            "地图快照（旧）",
                            "只看地图快照与位姿（旧 8765 链路，不建图）"
                        )
                    }
                    // 【2026-12-11 21:30】官方建图（走机器人 9256，不走假云端）。
                    NavigationLink {
                        SlamView()
                    } label: {
                        entry(
                            "square.dashed.inset.filled",
                            .indigo,
                            "地图 / 建图",
                            "官方流程：扫描 → 命名 → 保存（走机器人 9256）"
                        )
                    }
                } footer: {
                    Text("相册和家长监护走假云端，技能和地图走机器人的 8765 服务。这些都不影响看家。")
                }
                // 【2026-12-14】机器人自己的升级入口。放在最后一节，跟上面那些"用机器人"的分开。
                Section {
                    NavigationLink {
                        RobotUpgradeView()
                    } label: {
                        entry(
                            "arrow.down.circle",
                            .green,
                            "机器人升级",
                            "检查新版本、下载并安装（最后要在机器人屏幕点一下）"
                        )
                    }
                    // 【2026-12-15 0.6.29】机器人日志（需要机器人 APK ≥ 4.9.291）。
                    NavigationLink {
                        RobotLogsView()
                    } label: {
                        entry(
                            "doc.text.magnifyingglass",
                            .gray,
                            "机器人日志",
                            "看最近的运行日志、按关键词查、复制或分享"
                        )
                    }
                    // 【2026-12-15 0.6.30】自定义唤醒词（需要机器人 APK ≥ 4.9.293）。
                    NavigationLink {
                        WakeWordView()
                    } label: {
                        entry(
                            "waveform",
                            .blue,
                            "唤醒词",
                            "改「小智小智」这类追加唤醒词，保存后重启机器人生效"
                        )
                    }
                } footer: {
                    Text("升级包放在电脑/NAS 的更新目录里。下载和校验全自动，但「安装」必须由人在机器人屏幕上确认——普通应用没有 root，这是 Android 的限制。\n\n日志只从机器人本地读出（需要登录密码），里面含家庭对话文字，请只发给信任的人。")
                }
            }
            .navigationTitle("更多")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showMap) {
                MapSheet()
            }
            .task {
                await more.attach(host: robot.host, port: robot.port, password: robot.password)
            }
        }
    }

    private func entry(_ icon: String, _ tint: Color, _ title: String, _ subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 机器人升级

/// 机器人 APK 的检查 / 下载 / 拉起安装器 / 回滚。
///
/// **最后一步躲不掉**：普通应用既没有 root 也没有系统签名，Android 只提供"带确认"的安装接口，
/// 所以下载完成后会在机器人屏幕上弹「是否安装」，需要人到跟前点一下。
/// 这一点写在这里，免得以后又有人以为可以全自动。
struct RobotUpgradeView: View {
    @EnvironmentObject private var robot: RobotService

    @State private var currentName = "—"
    @State private var currentCode = 0
    @State private var latestName = "—"
    @State private var latestCode = 0
    @State private var hasUpdate = false
    @State private var notes: [String] = []
    @State private var releasedAt = ""
    @State private var state = "idle"
    @State private var percent = 0
    @State private var message = ""
    @State private var hasReady = false
    @State private var readyName = ""
    @State private var base = ""
    @State private var baseEdit = ""
    @State private var busy = false
    @State private var errorText: String?

    var body: some View {
        List {
            Section("版本") {
                labeled("机器人当前", "\(currentName)（\(currentCode)）")
                labeled("更新目录里", "\(latestName)（\(latestCode)）")
                if !releasedAt.isEmpty { labeled("发布时间", releasedAt) }
                Text(hasUpdate ? "有新版本可装" : "已是最新")
                    .font(.callout)
                    .foregroundStyle(hasUpdate ? Color.green : Color.secondary)
            }

            if !notes.isEmpty {
                Section("这一版改了什么") {
                    ForEach(notes, id: \.self) { note in
                        Text("• \(note)").font(.callout)
                    }
                }
            }

            Section {
                Button(busy ? "处理中…" : "检查更新") {
                    Task { await doCheck() }
                }
                .disabled(busy)

                Button("下载并升级") {
                    Task { await doDownload(autoApply: true) }
                }
                .disabled(busy || !hasUpdate)

                Button("只下载，稍后装") {
                    Task { await doDownload(autoApply: false) }
                }
                .disabled(busy || !hasUpdate)

                if hasReady {
                    Button(openInstallerTitle) {
                        Task { await doApply() }
                    }
                }
            } header: {
                Text("操作")
            } footer: {
                Text("「下载并升级」会自动下载、校验（包名 + 版本号 + SHA-256），然后弹出系统安装器。弹出后请到机器人屏幕上点「安装」。\n\n⚠️ Android 不允许安装版本号比当前低的包（真机试过：会显示「应用未安装」）。所以没有「一键回滚」——新版本若有问题，由助手重新发一版**版本号更高**的修复包即可。")
            }

            if state == "downloading" {
                Section("进度") {
                    ProgressView(value: Double(percent), total: 100)
                    Text("\(percent)%　\(message)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if !message.isEmpty {
                Section("状态") {
                    Text(message).font(.callout)
                }
            }

            if let e = errorText {
                Section("出错了") {
                    Text(e).font(.footnote).foregroundStyle(.red)
                }
            }

            Section {
                TextField("http://192.168.1.240:8899/zenbo-updates", text: $baseEdit)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.footnote)
                Button("保存地址") { Task { await doSaveBase() } }
                    .disabled(busy || baseEdit.isEmpty)
            } header: {
                Text("更新地址")
            } footer: {
                Text("搬家后把这里改成 NAS 上的地址即可，不用重新编译。当前：\(base)")
            }
        }
        .navigationTitle("机器人升级")
        .navigationBarTitleDisplayMode(.inline)
        .task { await doCheck() }
    }

    private var openInstallerTitle: String {
        readyName.isEmpty ? "打开安装器" : "打开安装器（已下载 \(readyName)）"
    }

    private func labeled(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.callout)
    }

    // MARK: 网络

    @MainActor
    private func client() async -> RobotWebAPI {
        let c = RobotWebAPI(host: robot.host, port: robot.port)
        _ = try? await c.login(password: robot.password)
        return c
    }

    @MainActor
    private func apply(_ r: [String: Any]) {
        if let v = r["currentName"] as? String { currentName = v }
        if let v = r["currentCode"] as? NSNumber { currentCode = v.intValue }
        if let v = r["latestName"] as? String { latestName = v }
        if let v = r["latestCode"] as? NSNumber { latestCode = v.intValue }
        if let v = r["hasUpdate"] as? Bool { hasUpdate = v }
        if let v = r["notes"] as? [String] { notes = v }
        if let v = r["releasedAt"] as? String { releasedAt = v }
        if let v = r["state"] as? String { state = v }
        if let v = r["percent"] as? NSNumber { percent = v.intValue }
        if let v = r["msg"] as? String { message = v }
        if let v = r["hasReady"] as? Bool { hasReady = v }
        if let v = r["readyName"] as? String, !v.isEmpty { readyName = v }
        if let v = r["base"] as? String, !v.isEmpty {
            base = v
            if baseEdit.isEmpty { baseEdit = v }
        }
    }

    @MainActor
    private func doCheck() async {
        busy = true
        errorText = nil
        defer { busy = false }
        let c = await client()
        do {
            let r = try await c.get("/update/check")
            guard (r["ok"] as? Bool) == true else {
                errorText = r["msg"] as? String ?? "检查失败"
                return
            }
            apply(r)
        } catch {
            errorText = error.localizedDescription
        }
    }

    @MainActor
    private func doDownload(autoApply: Bool) async {
        busy = true
        errorText = nil
        defer { busy = false }
        let c = await client()
        do {
            let r = try await c.post("/update/download", form: ["url": ""])
            guard (r["ok"] as? Bool) == true else {
                errorText = r["msg"] as? String ?? "下载没有开始"
                return
            }
            state = "downloading"
            message = "开始下载…"
            // 16MB 在机器人 WiFi 上大约 20 秒；给足 4 分钟
            for _ in 0..<240 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let s = try await c.get("/update/status")
                apply(s)
                if state != "downloading" { break }
            }
            if autoApply && state == "ready" {
                await doApplyInternal(c)
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    @MainActor
    private func doApply() async {
        busy = true
        errorText = nil
        defer { busy = false }
        let c = await client()
        await doApplyInternal(c)
    }

    @MainActor
    private func doApplyInternal(_ c: RobotWebAPI) async {
        do {
            let r = try await c.post("/update/apply", form: [:])
            message = r["msg"] as? String ?? "已拉起安装器"
            state = "installing"
        } catch {
            errorText = error.localizedDescription
        }
    }

    @MainActor
    private func doSaveBase() async {
        busy = true
        errorText = nil
        defer { busy = false }
        let c = await client()
        do {
            let r = try await c.post("/update/base", form: ["url": baseEdit])
            if (r["ok"] as? Bool) == true {
                base = r["base"] as? String ?? baseEdit
                message = "更新地址已改为 \(base)"
            } else {
                errorText = r["msg"] as? String ?? "保存失败"
            }
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - 机器人日志（2026-12-15，IPA 0.6.29 / 机器人 APK ≥ 4.9.291）

/// 一条日志文件（来自机器人 `GET /logs`）。
struct RobotLogFile: Identifiable, Equatable {
    let name: String
    let size: Int
    let mtime: Double
    var id: String { name }

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    var timeText: String {
        let d = Date(timeIntervalSince1970: mtime / 1000)
        return RobotLogsView.df.string(from: d)
    }
}

/// 看机器人本地的运行日志：列表 → 看尾部（可按关键词过滤）→ 复制 / 系统分享。
///
/// 只读：调用的都是机器人 8765 的 GET 接口（/logs /logtail /logfile），需要先登录密码。
/// 日志里会有"它听到的话 / 它回答的话 / 调了哪个动作工具"，属于家庭对话文字，页面里也写明只发给信任的人。
struct RobotLogsView: View {
    @EnvironmentObject private var robot: RobotService

    @State private var files: [RobotLogFile] = []
    @State private var totalBytes = 0
    @State private var keepDays = 14
    @State private var writing = false
    @State private var selected = ""
    @State private var tailName = ""
    @State private var tailLines: [String] = []
    @State private var filter = ""
    @State private var fullText = ""
    @State private var busy = false
    @State private var copied = false
    @State private var note = ""
    @State private var errorText: String?

    static let df: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    private var visibleText: String {
        tailLines.joined(separator: "\n")
    }

    var body: some View {
        List {
            Section {
                if let e = errorText {
                    Text(e).font(.footnote).foregroundStyle(.red)
                }
                if files.isEmpty {
                    Text(busy ? "正在读取…" : "还没有日志文件").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(files) { f in
                    Button {
                        Task { await open(f) }
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.name)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                                Text(f.timeText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(f.sizeText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if f.name == selected {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                Button(busy ? "正在刷新…" : "刷新列表") {
                    Task { await refresh() }
                }
                .disabled(busy)
            } header: {
                Text("日志文件")
            } footer: {
                Text("机器人保留最近 \(keepDays) 天\(writing ? "（正在写）" : "")，共 \(files.count) 个文件、\(ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file))。日志在机器人本地，含家庭对话文字，只发给信任的人。")
            }

            Section {
                HStack(spacing: 8) {
                    TextField("关键词（留空=全部）", text: $filter)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.callout)
                        .onSubmit { Task { await reloadTail() } }
                    Button("过滤") { Task { await reloadTail() } }
                        .buttonStyle(.borderless)
                        .disabled(busy || selected.isEmpty)
                }
                Text(tailName.isEmpty ? "未选择文件" : (filter.trimmingCharacters(in: .whitespaces).isEmpty ? "\(tailName) · 末尾 \(tailLines.count) 行" : "\(tailName) · 匹配「\(filter)」 \(tailLines.count) 行"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("查看")
            } footer: {
                Text("默认显示所选文件最后 300 行；在机器人日志里，`它听到=[…]`、`小智回答=[…]`、`工具→/工具←`、`ERROR` 是定位问题最常用的几行。")
            }

            if !tailLines.isEmpty {
                Section("内容") {
                    Text(visibleText)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Section {
                Button(copied ? "已复制" : "复制当前显示") {
                    UIPasteboard.general.string = visibleText
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                }
                .disabled(visibleText.isEmpty)

                if !visibleText.isEmpty {
                    ShareLink(item: visibleText) {
                        Label("分享当前显示", systemImage: "square.and.arrow.up")
                    }
                }

                Button(fullText.isEmpty ? "读取整份日志" : "重新读取整份日志") {
                    Task { await loadFull() }
                }
                .disabled(busy || selected.isEmpty)

                if !fullText.isEmpty {
                    ShareLink(item: fullText) {
                        Label("分享整份日志（\(fullText.count) 字）", systemImage: "square.and.arrow.up")
                    }
                }

                if !note.isEmpty {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("导出")
            } footer: {
                Text("整份日志最多读取末尾 512KB（更大的文件会被截断开头）。复制或分享后可以直接发给助手定位问题。")
            }
        }
        .navigationTitle("机器人日志")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
    }

    // MARK: 网络（与 RobotUpgradeView 同法：每次现建客户端并登录一次）

    @MainActor
    private func client() async -> RobotWebAPI {
        let c = RobotWebAPI(host: robot.host, port: robot.port)
        _ = try? await c.login(password: robot.password)
        return c
    }

    @MainActor
    private func refresh() async {
        busy = true
        errorText = nil
        note = ""
        defer { busy = false }
        let c = await client()
        do {
            let r = try await c.get("/logs")
            guard (r["ok"] as? Bool) == true else {
                errorText = r["msg"] as? String ?? "读取日志列表失败（机器人 APK 可能低于 4.9.291）"
                return
            }
            let arr = r["files"] as? [[String: Any]] ?? []
            files = arr.compactMap { o in
                guard let n = o["name"] as? String else { return nil }
                let size = (o["size"] as? NSNumber)?.intValue ?? 0
                let mtime = (o["mtime"] as? NSNumber)?.doubleValue ?? 0
                return RobotLogFile(name: n, size: size, mtime: mtime)
            }
            totalBytes = (r["totalBytes"] as? NSNumber)?.intValue ?? files.reduce(0) { $0 + $1.size }
            keepDays = (r["keepDays"] as? NSNumber)?.intValue ?? 14
            writing = (r["writing"] as? Bool) ?? false
            if selected.isEmpty || !files.contains(where: { $0.name == selected }) {
                selected = files.first?.name ?? ""
                filter = ""
                fullText = ""
            }
            if !selected.isEmpty { await reloadTail() }
        } catch {
            errorText = error.localizedDescription
        }
    }

    @MainActor
    private func open(_ f: RobotLogFile) async {
        selected = f.name
        filter = ""
        tailLines = []
        tailName = f.name
        fullText = ""
        note = ""
        await reloadTail()
    }

    @MainActor
    private func reloadTail() async {
        guard !selected.isEmpty else { return }
        busy = true
        errorText = nil
        defer { busy = false }
        let c = await client()
        do {
            var q = ["name": selected, "lines": "300"]
            let kw = filter.trimmingCharacters(in: .whitespacesAndNewlines)
            if !kw.isEmpty { q["q"] = kw }
            let r = try await c.get("/logtail", query: q)
            guard (r["ok"] as? Bool) == true else {
                errorText = r["msg"] as? String ?? "读取日志失败"
                return
            }
            tailName = r["name"] as? String ?? selected
            tailLines = r["lines"] as? [String] ?? []
            if !kw.isEmpty && tailLines.isEmpty {
                note = "没有匹配「\(kw)」的行"
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    @MainActor
    private func loadFull() async {
        guard !selected.isEmpty else { return }
        busy = true
        errorText = nil
        defer { busy = false }
        let c = await client()
        do {
            let r = try await c.get("/logfile", query: ["name": selected])
            guard (r["ok"] as? Bool) == true else {
                errorText = r["msg"] as? String ?? "读取整份日志失败"
                return
            }
            fullText = r["text"] as? String ?? ""
            note = "已读取整份日志（\(fullText.count) 字），可以点上面的分享"
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - 唤醒词（2026-12-15，IPA 0.6.30 / 机器人 APK ≥ 4.9.293）

/// 管理追加到官方中文唤醒词表里的自定义词（如「小智小智」「你好小智」）。
///
/// 官方内置词（嗨小布、嘿小布、你好小威 等）写死在语音引擎里，改不掉；
/// 这里改的是 `/sdcard/Logs/ChtSetJson.txt`，官方只在启动绑定时读一次，
/// 所以保存后必须重启机器人。IPA 没有重启机器人的能力，需要手动断电/重启。
struct WakeWordView: View {
    @EnvironmentObject private var robot: RobotService

    @State private var words: [String] = []
    @State private var input = ""
    @State private var builtin = "嗨小布、嘿小布 等官方内置词始终生效，无法去掉"
    @State private var maxCount = 8
    @State private var minLen = 2
    @State private var maxLen = 6
    @State private var loaded = false
    @State private var dirty = false
    @State private var busy = false
    @State private var savedMessage = ""
    @State private var errorText: String?
    @State private var showClear = false

    var body: some View {
        List {
            Section {
                if let e = errorText {
                    Text(e).font(.footnote).foregroundStyle(.red)
                }
                if !loaded && busy {
                    Text("正在读取…").font(.callout).foregroundStyle(.secondary)
                }
                if loaded && words.isEmpty {
                    Text("还没有自定义唤醒词（只剩官方内置词）")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                ForEach(words, id: \.self) { w in
                    HStack {
                        Image(systemName: "waveform")
                            .foregroundStyle(.blue)
                        Text(w).font(.body.weight(.medium))
                        Spacer()
                        Button {
                            words.removeAll { $0 == w }
                            dirty = true
                            savedMessage = ""
                            errorText = nil
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                    }
                }
                if !savedMessage.isEmpty {
                    Text(savedMessage).font(.footnote).foregroundStyle(.green)
                }
            } header: {
                Text("自定义唤醒词（\(words.count)/\(maxCount)）")
            } footer: {
                Text("这些词是追加在官方内置词后面的：\(builtin)。内置词去不掉，只能加/删这里列出的自定义词。")
            }

            Section {
                HStack(spacing: 8) {
                    TextField("输入 \(minLen)~\(maxLen) 个汉字", text: $input)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { addWord() }
                    Button("添加") { addWord() }
                        .buttonStyle(.borderless)
                        .disabled(busy)
                }
            } header: {
                Text("添加")
            } footer: {
                Text("只能中文，每个词 \(minLen)~\(maxLen) 个字，最多 \(maxCount) 个；不要用标点或空格。")
            }

            Section {
                Button(dirty ? "保存到机器人（有修改）" : "保存到机器人") {
                    Task { await save() }
                }
                .disabled(busy || !loaded || !dirty)

                Button("重新读取") {
                    Task { await load() }
                }
                .disabled(busy)

                Button("清空自定义词…") {
                    showClear = true
                }
                .foregroundStyle(.red)
                .disabled(busy || !loaded)
            } header: {
                Text("保存")
            } footer: {
                Text("保存后需要重启机器人一次才生效（官方只在启动时读取词表）。重启后可以喊一下新词确认；内置「嗨小布」等词仍会生效。")
            }
        }
        .navigationTitle("唤醒词")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .confirmationDialog("清空所有自定义唤醒词？", isPresented: $showClear, titleVisibility: .visible) {
            Button("清空并保存", role: .destructive) {
                Task { await save(clear: true) }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("清空后只剩官方内置词（嗨小布等），「小智小智」这类词将不再有效；保存后要重启机器人才生效。")
        }
    }

    private func isChinese(_ s: String) -> Bool {
        let chars = Array(s)
        guard chars.count >= minLen && chars.count <= maxLen else { return false }
        return chars.allSatisfy { ch in
            guard let v = ch.unicodeScalars.first?.value else { return false }
            return v >= 0x4e00 && v <= 0x9fa5
        }
    }

    private func addWord() {
        let w = input.trimmingCharacters(in: .whitespacesAndNewlines)
        errorText = nil
        savedMessage = ""
        guard isChinese(w) else {
            errorText = "唤醒词只能是中文，长度 \(minLen)~\(maxLen) 个字：「\(w)」不符合"
            return
        }
        guard !words.contains(w) else {
            errorText = "「\(w)」已经在列表里了"
            return
        }
        guard words.count < maxCount else {
            errorText = "最多只能保存 \(maxCount) 个唤醒词"
            return
        }
        words.append(w)
        input = ""
        dirty = true
    }

    @MainActor
    private func client() async -> RobotWebAPI {
        let c = RobotWebAPI(host: robot.host, port: robot.port)
        _ = try? await c.login(password: robot.password)
        return c
    }

    @MainActor
    private func load() async {
        busy = true
        errorText = nil
        savedMessage = ""
        defer { busy = false }
        let c = await client()
        do {
            let r = try await c.get("/wakeword")
            guard (r["ok"] as? Bool) == true else {
                errorText = r["msg"] as? String ?? "读取唤醒词失败（机器人 APK 可能低于 4.9.293）"
                return
            }
            words = r["custom"] as? [String] ?? []
            if let b = r["builtin"] as? String, !b.isEmpty { builtin = b }
            if let n = (r["minLen"] as? NSNumber)?.intValue, n > 0 { minLen = n }
            if let n = (r["maxLen"] as? NSNumber)?.intValue, n > 0 { maxLen = n }
            if let n = (r["maxCount"] as? NSNumber)?.intValue, n > 0 { maxCount = n }
            dirty = false
            loaded = true
        } catch {
            errorText = error.localizedDescription
        }
    }

    @MainActor
    private func save(clear: Bool = false) async {
        busy = true
        errorText = nil
        savedMessage = ""
        defer { busy = false }
        let c = await client()
        do {
            let list = clear ? "" : words.joined(separator: ",")
            let r = try await c.post("/wakeword", form: ["set": list])
            guard (r["ok"] as? Bool) == true else {
                errorText = r["msg"] as? String ?? "保存失败"
                return
            }
            if clear { words = [] }
            if let arr = r["custom"] as? [String] { words = arr }
            dirty = false
            savedMessage = r["msg"] as? String ?? "已保存，重启机器人后生效"
        } catch {
            errorText = error.localizedDescription
        }
    }
}
