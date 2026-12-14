import SwiftUI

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
                    // 【2026-12-10】地图原来只在"通话/看家全屏页"的顶栏里，
                    // 不进那个界面根本找不到。这里给一个固定入口。
                    Button {
                        showMap = true
                    } label: {
                        entry(
                            "map",
                            .teal,
                            "地图 / 建图",
                            "看地图、关键帧进度、与上一点的距离"
                        )
                    }
                    // 【2026-12-11 21:30】官方建图（走机器人 9256，不走假云端）。
                    NavigationLink {
                        SlamView()
                    } label: {
                        entry(
                            "square.dashed.inset.filled",
                            .indigo,
                            "开始建图",
                            "遥控机器人扫房间，地图由机器人实时推过来"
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
                } footer: {
                    Text("升级包放在电脑/NAS 的更新目录里。下载和校验全自动，但「安装」必须由人在机器人屏幕上确认——普通应用没有 root，这是 Android 的限制。")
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

                Button("回滚到上一版") {
                    Task { await doRollback() }
                }
                .disabled(busy)
            } header: {
                Text("操作")
            } footer: {
                Text("「下载并升级」会自动下载、校验（包名 + 版本号 + SHA-256），然后弹出系统安装器。弹出后请到机器人屏幕上点「安装」。")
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
    private func doRollback() async {
        busy = true
        errorText = nil
        defer { busy = false }
        let c = await client()
        do {
            let r = try await c.post("/update/rollback", form: [:])
            guard (r["ok"] as? Bool) == true else {
                errorText = r["msg"] as? String ?? "回滚没有开始"
                return
            }
            state = "downloading"
            message = "正在下载上一版…"
            for _ in 0..<240 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let s = try await c.get("/update/status")
                apply(s)
                if state != "downloading" { break }
            }
            if state == "ready" { await doApplyInternal(c) }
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
