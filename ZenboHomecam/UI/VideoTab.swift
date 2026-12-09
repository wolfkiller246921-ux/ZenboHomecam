import SwiftUI

struct VideoTab: View {
    @EnvironmentObject private var robot: RobotService

    private let qualities: [(Int, String)] = [
        (0, "默认"),
        (80, "1080P"),
        (64, "720P"),
        (32, "480P"),
        (16, "360P"),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("粘贴 B 站链接或 BV 号", text: $robot.videoLink)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("在机器人上播放") {
                        Task { await robot.playVideo() }
                    }
                    .disabled(robot.videoLink.trimmingCharacters(in: .whitespaces).isEmpty)
                } footer: {
                    Text("播放的是机器人屏幕，手机这边只做遥控。看家通话时不要点视频，会抢屏幕。")
                }

                Section("正在播放") {
                    LabeledContent("标题", value: robot.videoTitle.isEmpty ? "无" : robot.videoTitle)
                    LabeledContent("状态", value: robot.videoMessage.isEmpty ? "空闲" : robot.videoMessage)
                    LabeledContent(
                        "进度",
                        value: "\(seconds(robot.videoPos)) / \(seconds(robot.videoDur))"
                    )
                    Slider(
                        value: Binding(
                            get: { robot.videoPos },
                            set: { robot.videoPos = $0 }
                        ),
                        in: 0...Double(max(robot.videoDur, 1)),
                        onEditingChanged: { editing in
                            if !editing {
                                Task { await robot.seekVideo(milliseconds: Int(robot.videoPos)) }
                            }
                        }
                    )
                    HStack(spacing: 16) {
                        Button {
                            Task { await robot.toggleVideoPause(true) }
                        } label: {
                            Label("暂停", systemImage: "pause.fill")
                        }
                        Button {
                            Task { await robot.toggleVideoPause(false) }
                        } label: {
                            Label("继续", systemImage: "play.fill")
                        }
                    }
                    .buttonStyle(.bordered)
                }

                Section("清晰度") {
                    Picker("清晰度", selection: Binding(
                        get: { robot.quality },
                        set: { value in Task { await robot.setQuality(value) } }
                    )) {
                        ForEach(qualities.indices, id: \.self) { index in
                            Text(qualities[index].1).tag(qualities[index].0)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    LabeledContent("当前", value: robot.qualityName.isEmpty ? "未知" : robot.qualityName)
                    HStack {
                        Image(systemName: "speaker.fill")
                        Slider(
                            value: Binding(
                                get: { Double(robot.videoVolume) },
                                set: { robot.videoVolume = Int($0) }
                            ),
                            in: 0...100,
                            onEditingChanged: { editing in
                                if !editing {
                                    Task { await robot.setVideoVolume(robot.videoVolume) }
                                }
                            }
                        )
                        Text("\(robot.videoVolume)")
                            .font(.caption.monospacedDigit())
                    }
                } header: {
                    Text("音量")
                } footer: {
                    Text("这个音量只管视频播放器，和音乐的媒体音量是两套，互不影响。")
                }

                Section {
                    if let image = robot.qrImage {
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 200, height: 200)
                            .frame(maxWidth: .infinity)
                    }
                    Button("扫码登录 B 站") {
                        Task { await robot.startQrLogin() }
                    }
                    if !robot.qrMessage.isEmpty {
                        Text(robot.qrMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if robot.biliLoggedIn {
                        Label("已登录", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    }
                } header: {
                    Text("B 站登录")
                } footer: {
                    Text("登录态保存在机器人上，登录一次以后不用再扫。Cookie 过期时这里会提示重新扫码。")
                }

            }
            .navigationTitle("视频")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func seconds(_ value: Double) -> String {
        guard value > 0 else { return "0:00" }
        let total = Int(value)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
