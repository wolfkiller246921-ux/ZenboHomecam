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

    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                linkBar
                Divider()
                List {
                    historySection
                }
                .listStyle(.plain)
                Divider()
                playerBar
            }
            .navigationTitle("视频")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
            }
            .sheet(isPresented: $showSettings) {
                NavigationStack {
                    Form {
                        qrSection
                        qualitySection
                        volumeSection
                    }
                    .navigationTitle("视频设置")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showSettings = false }
                        }
                    }
                }
            }
            .task {
                await robot.loadHistory()
                await robot.refreshVideo()
            }
            .task {
                // 【4.9.315】视频页自己刷 /status：1 秒一拍，机器人开始播了播放条立刻跟上
                while !Task.isCancelled {
                    await robot.refreshVideo()
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
    }

    /// 顶部固定：粘链接 → 直接播。以前这段在 Form 第一个 Section，
    /// 播放起来想再推一条得滚回顶部。
    private var linkBar: some View {
        HStack(spacing: 8) {
            TextField("粘贴 B 站链接或 BV 号", text: $robot.videoLink)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Button {
                Task {
                    await robot.playVideo()
                    await robot.refreshVideo()
                }
            } label: {
                Text("播放")
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(robot.videoLink.trimmingCharacters(in: .whitespaces).isEmpty
                                  ? Color(.tertiarySystemFill) : ZTheme.brand)
                    )
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(robot.videoLink.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    /// 底部常驻播放条：标题、进度、上一首/播放/停止、音量。
    /// 以前这些都在 Form 中段，播放时想拖进度得往上滚。
    private var playerBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(robot.videoTitle.isEmpty ? "没有在播放" : robot.videoTitle)
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                    Text("\(seconds(robot.videoPos)) / \(seconds(robot.videoDur)) · \(playStateText)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button {
                    Task { await robot.toggleVideoPause(robot.videoPlaying) }
                } label: {
                    Image(systemName: robot.videoPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 20, weight: .semibold))
                }
                .buttonStyle(.plain)
                .disabled(robot.videoDur <= 0)
                Button {
                    Task { await robot.stopVideo() }
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)

            progressSlider
                .padding(.horizontal, 10)

            HStack(spacing: 8) {
                Image(systemName: "speaker.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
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
                .frame(maxWidth: 160)
                Text("\(robot.robotVolume)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
        }
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }

    private var linkSection: some View {
        Section {
            HStack(spacing: 8) {
                TextField("粘贴 B 站链接或 BV 号", text: $robot.videoLink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !robot.videoLink.isEmpty {
                    Button {
                        robot.videoLink = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空链接")
                }
            }
            Button {
                Task {
                    await robot.playVideo()
                    await robot.refreshVideo()
                }
            } label: {
                Label("在机器人上播放", systemImage: "play.rectangle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
            .disabled(robot.videoLink.trimmingCharacters(in: .whitespaces).isEmpty)
        } footer: {
            Text("播放的是机器人屏幕，手机这边只做遥控。看家通话时不要点视频，会抢屏幕。")
        }
    }

    private var playingSection: some View {
        Section("正在播放") {
            LabeledContent("标题", value: robot.videoTitle.isEmpty ? "无" : robot.videoTitle)
            LabeledContent("状态", value: playStateText)
            LabeledContent(
                "进度",
                value: "\(seconds(robot.videoPos)) / \(seconds(robot.videoDur))"
            )
            progressSlider
            if robot.videoDur <= 0 {
                Text("还没读到时长，等开始播放后再拖进度")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button {
                    Task { await robot.toggleVideoPause(robot.videoPlaying) }
                } label: {
                    Label(robot.videoPlaying ? "暂停" : "继续",
                          systemImage: robot.videoPlaying ? "pause.fill" : "play.fill")
                }
                Button(role: .destructive) {
                    Task { await robot.stopVideo() }
                } label: {
                    Label("停止", systemImage: "stop.fill")
                }
            }
            .buttonStyle(.bordered)
        }
    }

    /// What the user cares about: playing, paused or stopped. The robot's own
    /// message ("跳到 928 秒") is a last-action note, not a state.
    private var playStateText: String {
        if robot.videoPlaying { return "播放中" }
        if robot.videoPaused { return "已暂停" }
        if robot.videoDur > 0 { return "已停止" }
        return "空闲"
    }

    private var progressSlider: some View {
        Slider(
            value: Binding(
                get: { robot.videoPos },
                set: { robot.videoPos = $0 }
            ),
            in: 0...Double(max(robot.videoDur, 1)),
            onEditingChanged: { editing in
                if !editing && robot.videoDur > 0 {
                    Task { await robot.seekVideo(milliseconds: Int(robot.videoPos)) }
                }
            }
        )
        .disabled(robot.videoDur <= 0)
    }

    private var historySection: some View {
        Section {
            if robot.history.isEmpty {
                Text("还没有播放记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(robot.history) { item in
                    Button {
                        robot.videoLink = item.url
                        Task {
                            await robot.playVideo()
                            await robot.refreshVideo()
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.subheadline)
                                .lineLimit(2)
                            Text(item.url)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
                Button("清空历史", role: .destructive) {
                    Task { await robot.clearHistory() }
                }
            }
        } header: {
            HStack {
                Text("播放历史")
                Spacer()
                Button("刷新") {
                    Task { await robot.loadHistory() }
                }
                .font(.caption)
            }
        } footer: {
            Text("历史存在机器人上，点一条就会重新推给机器人播放。")
        }
    }

    private var qrSection: some View {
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

    private var qualitySection: some View {
        Section {
            Picker("清晰度", selection: Binding(
                get: { robot.quality },
                set: { value in Task { await robot.setQuality(value) } }
            )) {
                ForEach(qualities.indices, id: \.self) { index in
                    Text(qualities[index].1).tag(qualities[index].0)
                }
            }
            .pickerStyle(.segmented)
            LabeledContent("当前", value: robot.qualityName.isEmpty ? "未知" : robot.qualityName)
        } header: {
            Text("清晰度")
        }
    }

    private var volumeSection: some View {
        Section {
            HStack {
                Image(systemName: "speaker.fill")
                volumeSlider
                Text("\(robot.robotVolume)")
                    .font(.caption.monospacedDigit())
            }
        } header: {
            Text("音量")
        } footer: {
            Text("这条就是机器人的媒体音量，和音乐页共用。")
        }
    }

    private var volumeSlider: some View {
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
    }

    private func seconds(_ value: Double) -> String {
        guard value > 0 else { return "0:00" }
        let total = Int(value / 1000)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}
