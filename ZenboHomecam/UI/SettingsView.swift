import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: HomecamModel
    @Environment(\.dismiss) private var dismiss
    @State private var portText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("192.168.1.240", text: $model.settings.host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("443", text: $portText)
                        .keyboardType(.numberPad)
                        .onChange(of: portText) { _, newValue in
                            let digits = newValue.filter(\.isNumber)
                            if digits != newValue { portText = digits }
                            if let port = Int(digits), (1...65535).contains(port) {
                                model.settings.port = port
                            }
                        }
                    TextField("留空则直连上面的 IP", text: $model.settings.domainOverride)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } header: {
                    Text("假云端")
                } footer: {
                    Text("主机默认 192.168.1.240，端口 443。不要把端口写进主机。域名覆盖填 rbrtcapi.asus.com 这类名字时，手机 DNS 必须把 asus 域名指到假云端电脑；留空则直接连 IP，不用改 DNS。")
                }

                Section {
                    Toggle("信任自签证书", isOn: $model.settings.trustSelfSigned)
                } footer: {
                    Text("打开后，这个 App 接受假云端的自签证书。关掉则只走系统信任，需要把假云端 CA 装进 iPhone，并在「证书信任设置」里打开完全信任。Info.plist 的 ATS 例外只放行连接，不能代替这个开关。")
                }

                Section {
                    Picker("呼叫类型", selection: $model.settings.callStyle) {
                        ForEach(CallStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                } footer: {
                    Text("看家发送 video_call=false、home_camera=true，这是假云端注释里能弹出官方来电界面的那条。视频电话发送 video_call=true，走通讯录分支。两种都只发信令。")
                }

                Section {
                    Picker("媒体策略", selection: $model.settings.strategy) {
                        ForEach(MediaStrategy.all.indices, id: \.self) { index in
                            Text(MediaStrategy.all[index].title).tag(index)
                        }
                    }
                    Text(MediaStrategy.at(model.settings.strategy).detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("呼叫前先挂断一次", isOn: $model.settings.hangupBeforeCall)
                    Toggle("使用 STUN", isOn: $model.settings.useStun)
                } header: {
                    Text("调试")
                } footer: {
                    Text("策略在点「看家/呼叫」时生效，换一条试就行，不用重装。A 只发视频、完全照官方；B/C 发音视频，区别是数据通道用老写法还是新写法；D 先等机器人自己开口。呼叫前挂断默认关——机器人挂断后可能把来电方拉黑一段时间。")
                }

                Section {
                    TextField("ZSERIAL001", text: $model.settings.robotUID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("机器人")
                } footer: {
                    Text("连接成功后，如果 listrobot 有结果，会写回这里。假云端固定是 ZSERIAL001。")
                }

                Section {
                    LabeledContent("CUSID", value: FakeCloudIdentity.cusId)
                    LabeledContent("用户 ticket", value: FakeCloudIdentity.userTicket)
                    Button("恢复默认主机") {
                        model.settings.host = "192.168.1.240"
                        model.settings.port = 443
                        model.settings.domainOverride = ""
                        model.settings.trustSelfSigned = true
                        model.settings.robotUID = FakeCloudIdentity.robotUID
                        model.settings.callStyle = .homeCamera
                        portText = "443"
                    }
                } footer: {
                    Text("改完需要重新连接。这些账号只存在于家里的假云端，不是华硕线上账号。")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                portText = String(model.settings.port)
            }
        }
    }
}
