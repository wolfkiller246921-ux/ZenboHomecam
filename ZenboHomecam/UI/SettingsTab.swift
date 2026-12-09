import SwiftUI

struct SettingsTab: View {
    @EnvironmentObject private var robot: RobotService
    @State private var portText = ""
    @State private var nasText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("机器人 IP", text: $robot.host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("端口", text: $portText)
                        .keyboardType(.numberPad)
                        .onChange(of: portText) { _, value in
                            let digits = value.filter(\.isNumber)
                            if digits != value { portText = digits }
                            if let parsed = Int(digits), (1...65535).contains(parsed) {
                                robot.port = parsed
                            }
                        }
                    SecureField("网页密码", text: $robot.password)
                    Button("连接机器人网页服务") {
                        Task { await robot.connect() }
                    }
                    Text(robot.message)
                        .font(.caption)
                        .foregroundStyle(robot.connected ? .green : .secondary)
                } header: {
                    Text("连接")
                } footer: {
                    Text("音乐、视频、设置走机器人自带的 8765 服务；看家走另一套 RTC，两者互不影响。这里只连 8765，不会碰相机。")
                }

                Section("机器人状态") {
                    LabeledContent("版本", value: robot.robotVersion.isEmpty ? "未知" : robot.robotVersion)
                    LabeledContent("电量", value: "\(robot.battery)%")
                    LabeledContent("充电", value: robot.charging ? "正在充电" : "未充电")
                    LabeledContent("剩余空间", value: robot.diskFree.isEmpty ? "未知" : robot.diskFree)
                }

                Section {
                    TextField("曲库地址", text: $nasText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("保存曲库地址") {
                        Task { await robot.saveNas(nasText) }
                    }
                    HStack {
                        Image(systemName: "music.note")
                        Slider(
                            value: Binding(
                                get: { Double(robot.musicVolume) },
                                set: { robot.musicVolume = Int($0) }
                            ),
                            in: 0...Double(max(robot.volumeMax, 1)),
                            onEditingChanged: { editing in
                                if !editing {
                                    Task { await robot.setMusicVolume(robot.musicVolume) }
                                }
                            }
                        )
                        Text("\(robot.musicVolume)/\(robot.volumeMax)")
                            .font(.caption.monospacedDigit())
                    }
                } header: {
                    Text("音乐")
                } footer: {
                    Text("曲库地址默认是电脑上的中转 \(robot.nasBase)。中转没开时，搜歌会返回 0 首。")
                }

                Section {
                    SecureField("新密码（至少 4 位）", text: $robot.newPassword)
                    Button("修改网页密码") {
                        Task { await robot.changePassword() }
                    }
                    .disabled(robot.newPassword.count < 4)
                } header: {
                    Text("安全")
                } footer: {
                    Text("改完以后，手机浏览器和这个 App 都要用新密码。")
                }

                Section("关于") {
                    Text("看家：Socket.IO 信令 + WebRTC 画面，机器人系统音量受它控制。")
                        .font(.caption)
                    Text("音乐：机器人出声走 /mplay，手机上听走本机播放器，两种模式在音乐页右上角切换。")
                        .font(.caption)
                    Text("相机只归看家用。这里的所有功能都不会调用 /live、/cam 这类接口。")
                        .font(.caption)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                portText = String(robot.port)
                nasText = robot.nasBase
            }
            .onChange(of: robot.nasBase) { _, value in
                if nasText.isEmpty { nasText = value }
            }
        }
    }
}
