import SwiftUI

/// The only settings screen. Everything the old gear sheet had lives here too,
/// so there is a single place to look.
struct SettingsTab: View {
    @EnvironmentObject private var robot: RobotService
    @EnvironmentObject private var homecam: HomecamModel

    @State private var portText = ""
    @State private var nasText = ""

    var body: some View {
        NavigationStack {
            Form {
                connectionSection
                statusSection
                homecamSection
                musicSection
                bidirectionalSection
                securitySection
                aboutSection
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                portText = String(robot.port)
                nasText = robot.nasBase
            }
            .onChange(of: robot.port) { _, value in
                let text = String(value)
                if portText != text { portText = text }
            }
        }
    }

    private var bidirectionalSection: some View {
        Section {
            Toggle("发送手机画面（双向视频）", isOn: $homecam.settings.sendLocalVideo)
            Text("打开后机器人屏幕上会显示你手机的摄像头画面。会额外占用手机电量和上行带宽。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("双向视频")
        }
    }

    private var aboutSection: some View {
        Section {
            LabeledContent("版本") {
                Text(Self.versionText)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            LabeledContent("机器人") {
                Text(robot.connected ? "已连接 \(robot.host)" : "未连接 \(robot.host)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("关于")
        }
    }

    /// Marketing version plus build number, so a screenshot is enough to tell
    /// which IPA is actually installed.
    static var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short)（\(build)）"
    }

    private var connectionSection: some View {
        Section {
            HStack(spacing: 8) {
                TextField("192.168.1.x", text: $robot.host)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("应用") {
                    Task { await robot.connect() }
                }
                .buttonStyle(.borderedProminent)
            }
            TextField("8765 端口", text: $portText)
                .keyboardType(.numberPad)
                .onChange(of: portText) { _, value in
                    let digits = value.filter(\.isNumber)
                    if digits != value { portText = digits }
                    if let parsed = Int(digits), (1...65535).contains(parsed) {
                        robot.port = parsed
                    }
                }
            SecureField("网页密码", text: $robot.password)
            Button("连接 / 重连") {
                Task { await robot.connect() }
            }
            Text(robot.message)
                .font(.caption)
                .foregroundStyle(robot.connected ? .green : .secondary)
        } header: {
            Text("音乐 · 视频 · 设置 的服务")
        } footer: {
            Text("这三页都走机器人自带的 8765 服务。看家走另一套 RTC，互不影响；这里不会调用任何相机接口。")
        }
    }

    private var statusSection: some View {
        Section("机器人状态") {
            LabeledContent("版本", value: robot.robotVersion.isEmpty ? "未知" : robot.robotVersion)
            LabeledContent("电量", value: "\(robot.battery)%")
            LabeledContent("充电", value: robot.charging ? "正在充电" : "未充电")
            LabeledContent("剩余空间", value: robot.diskFree.isEmpty ? "未知" : robot.diskFree)
            HStack(alignment: .top) {
                Text("负载")
                Spacer()
                Text(robot.robotLoad.isEmpty ? "未知" : robot.robotLoad)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            Button("刷新状态") {
                Task { await robot.refreshRobot() }
            }
        }
    }

    private var homecamSection: some View {
        Section {
            TextField("假云端主机", text: $homecam.settings.host)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            TextField("443", value: $homecam.settings.port, format: .number)
                .keyboardType(.numberPad)
            TextField("域名覆盖（可留空）", text: $homecam.settings.domainOverride)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Toggle("信任自签证书", isOn: $homecam.settings.trustSelfSigned)
            TextField("机器人 ID", text: $homecam.settings.robotUID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Picker("呼叫类型", selection: $homecam.settings.callStyle) {
                ForEach(CallStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
        } header: {
            Text("看家 · 假云端")
        } footer: {
            Text("看家的信令走这里，和上面的 8765 是两套。改完需要回看家页重新连接。")
        }
    }

    private var musicSection: some View {
        Section {
            TextField("曲库地址", text: $nasText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("保存曲库地址") {
                Task { await robot.saveNas(nasText) }
            }
            HStack {
                Image(systemName: "speaker.fill")
                Slider(
                    value: Binding(
                        get: { Double(robot.robotVolume) },
                        set: { robot.robotVolume = Int($0) }
                    ),
                    in: 0...Double(max(robot.volumeMax, 1)),
                    onEditingChanged: { editing in
                        if !editing {
                            Task { await robot.setRobotVolume(robot.robotVolume) }
                        }
                    }
                )
                Text("\(robot.robotVolume)/\(robot.volumeMax)")
                    .font(.caption.monospacedDigit())
            }
        } header: {
            Text("音乐")
        } footer: {
            Text("这条音量就是机器人的媒体音量，音乐和视频共用。曲库地址现在是电脑中转 \(robot.nasBase)，以后机器人搬回同一网段要改成 NAS 的地址。")
        }
    }

    private var securitySection: some View {
        Section {
            SecureField("新密码（至少 4 位）", text: $robot.newPassword)
            Button("修改网页密码") {
                Task { await robot.changePassword() }
            }
            .disabled(robot.newPassword.count < 4)
            Picker("媒体策略", selection: $homecam.settings.strategy) {
                ForEach(MediaStrategy.all.indices, id: \.self) { index in
                    Text(MediaStrategy.all[index].title).tag(index)
                }
            }
            Toggle("呼叫前先挂断一次", isOn: $homecam.settings.hangupBeforeCall)
            Toggle("使用 STUN", isOn: $homecam.settings.useStun)
        } header: {
            Text("安全与调试")
        } footer: {
            Text("策略在点「看家/呼叫」时生效。现在能用的只有 A（官方看家），其余留作对照。")
        }
    }
}
