import SwiftUI

// MARK: - 机器人服务（8765）

struct RobotServiceSettingsView: View {
    @EnvironmentObject private var robot: RobotService
    @State private var portText = ""

    var body: some View {
        Form {
            Section {
                HStack(spacing: 8) {
                    TextField("192.168.1.x", text: $robot.host)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("连接") {
                        Task { await robot.connect() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ZTheme.brand)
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
            } header: {
                Text("地址")
            } footer: {
                Text("密码已内置（新装不用手填）；只有自己改过机器人网页密码才需要在这里改。\n\(robot.message)")
                    .foregroundStyle(robot.connected ? .green : .secondary)
            }

            Section("机器人状态") {
                LabeledContent("版本", value: robot.robotVersion.isEmpty ? "未知" : robot.robotVersion)
                LabeledContent("电量", value: "\(robot.battery)%")
                LabeledContent("充电", value: robot.charging ? "正在充电" : "未充电")
                LabeledContent("剩余空间", value: robot.diskFree.isEmpty ? "未知" : robot.diskFree)
                LabeledContent("CPU 负载",
                               value: robot.robotLoad.isEmpty ? "未知" : robot.robotLoad)
                if !robot.robotLoadDetail.isEmpty {
                    HStack(alignment: .top) {
                        Text("硬件")
                        Spacer()
                        Text(robot.robotLoadDetail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }
                Button("刷新状态") {
                    Task { await robot.refreshRobot() }
                }
            }

            Section {
                SecureField("新密码（至少 4 位）", text: $robot.newPassword)
                Button("修改网页密码") {
                    Task { await robot.changePassword() }
                }
                .disabled(robot.newPassword.count < 4)
            } header: {
                Text("网页密码")
            }
        }
        .navigationTitle("机器人服务")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { portText = String(robot.port) }
    }
}

// MARK: - 假云端

struct FakeCloudSettingsView: View {
    @EnvironmentObject private var homecam: HomecamModel

    var body: some View {
        Form {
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
            } header: {
                Text("信令与文件")
            } footer: {
                Text("改完回看家页重新连接才会生效。")
            }
        }
        .navigationTitle("假云端")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 看家与视频电话

struct CallSettingsView: View {
    @EnvironmentObject private var homecam: HomecamModel

    var body: some View {
        Form {
            Section {
                ForEach(MediaStrategy.all.indices, id: \.self) { index in
                    Button {
                        homecam.settings.strategy = index
                        homecam.persistSettings()
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: homecam.settings.strategy == index
                                  ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(homecam.settings.strategy == index ? ZTheme.brand : .secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(MediaStrategy.all[index].title)
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(MediaStrategy.all[index].detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("媒体策略")
            } footer: {
                Text("「E」没有数据通道，只能看画面、不能遥控。")
            }

            Section {
                Toggle("呼叫前先挂断一次", isOn: $homecam.settings.hangupBeforeCall)
                Toggle("使用 STUN", isOn: $homecam.settings.useStun)
            } header: {
                Text("高级")
            } footer: {
                Text("「先挂断」用来清掉机器人上一次残留的通话；STUN 在跨网段时才需要。")
            }

            Section {
                Button(role: .destructive) {
                    homecam.settings.strategy = 0
                    homecam.settings.hangupBeforeCall = false
                    homecam.settings.useStun = false
                    homecam.persistSettings()
                } label: {
                    Text("恢复默认设置")
                }
            }
        }
        .navigationTitle("看家与视频电话")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 音乐与视频

struct MediaSettingsView: View {
    @EnvironmentObject private var robot: RobotService
    @State private var nasText = ""

    var body: some View {
        Form {
            Section {
                TextField("曲库地址", text: $nasText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Button("保存曲库地址") {
                    Task { await robot.saveNas(nasText) }
                }
            } header: {
                Text("曲库")
            } footer: {
                Text("现在是电脑中转 \(robot.nasBase)。")
            }

            Section {
                Picker("提醒铃声", selection: Binding(
                    get: { robot.ringtone },
                    set: { v in Task { await robot.saveRingtone(v) } }
                )) {
                    Text("内置铃声").tag("builtin")
                    Text("系统通知").tag("notify")
                    Text("系统闹钟").tag("alarm")
                    Text("来电铃声").tag("ring")
                }
            } header: {
                Text("提醒铃声")
            } footer: {
                Text("到点提醒时循环播放的铃声，立即生效；响的时候按屏幕「知道了」停止。")
            }

            Section {
                Text("音量已经挪到播放时会用到的地方：音乐页播放条、视频页播放条。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("音量")
            }
        }
        .navigationTitle("音乐与视频")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { nasText = robot.nasBase }
    }
}

// MARK: - 关于与日志

struct AboutSettingsView: View {
    @EnvironmentObject private var robot: RobotService
    @EnvironmentObject private var model: HomecamModel

    var body: some View {
        Form {
            Section {
                LabeledContent("版本", value: SettingsTab.versionText)
                LabeledContent("机器人服务") {
                    Text(robot.connected ? "已连接 \(robot.host)" : "未连接 \(robot.host)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("信令") {
                    Text(model.phase.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("关于")
            }

            Section {
                NavigationLink("连接日志") {
                    LogListView(lines: model.logs)
                }
            } header: {
                Text("排障")
            }
        }
        .navigationTitle("关于与日志")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct LogListView: View {
    let lines: [LogLine]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines) { line in
                    Text(line.display)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(line.tint)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(10)
        }
        .background(Color.black.opacity(0.9))
        .navigationTitle("连接日志")
        .navigationBarTitleDisplayMode(.inline)
    }
}
