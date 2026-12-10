import Foundation
import SwiftUI
import UIKit
import WebRTC

/// Shown from the moment `call` is emitted until the picture actually arrives.
/// The old build jumped straight to a full-screen spinner here, which looked
/// like a freeze whenever the robot refused the call.
struct DialingScreen: View {
    @EnvironmentObject private var model: HomecamModel

    private let accent = ZTheme.brand   // 统一到品牌蓝，别再自己定义第六种蓝

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 14) {
                Spacer(minLength: 0)
                Image(systemName: model.settings.callStyle == .videoCall ? "video.fill" : "house.fill")
                    .font(.system(size: 42))
                    .foregroundStyle(accent)
                Text(model.robotNickname)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                Text(headline)
                    .font(.headline)
                    .foregroundStyle(.white)
                if let since = model.dialStartedAt {
                    CallTimer(since: since)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.7))
                }
                if let issue = model.callIssue {
                    Text(issue)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 28)
                } else {
                    Text(hint)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white.opacity(0.6))
                        .padding(.horizontal, 28)
                }
                Spacer(minLength: 0)
                Button {
                    model.hangup()
                } label: {
                    Text(model.stage == .dialing ? "取消呼叫" : "挂断")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 36)
                        .padding(.vertical, 14)
                        .background(Color(red: 0.78, green: 0.18, blue: 0.16), in: Capsule())
                }
                .padding(.bottom, 40)
            }
        }
    }

    private var headline: String {
        switch model.stage {
        case .dialing: return "正在呼叫 Zenbo…"
        case .robotReady: return "机器人已接听，正在建立画面…"
        case .mediaTimeout: return "已接听，但画面还没到"
        case .connected: return "已接通"
        case .idle, .failed: return "等待中"
        }
    }

    private var hint: String {
        if model.settings.callStyle == .videoCall {
            return "机器人不在桌面时，需要有人在它屏幕上点「接听」，或对它说「接听」。"
        }
        return "看家由机器人自动接听。20 秒没有反应会按未接听处理并自动挂断。"
    }
}

/// Two-way video call. No driving, no head, no data-channel commands — the
/// official `CallControlFragment` sends none either.
struct VideoCallScreen: View {
    @EnvironmentObject private var model: HomecamModel
    @EnvironmentObject private var robot: RobotService
    @Environment(\.scenePhase) private var scenePhase

    @State private var showLog = false

    private let accent = ZTheme.brand   // 统一到品牌蓝，别再自己定义第六种蓝

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            RobotVideoView(track: model.remoteVideoTrack)
                .ignoresSafeArea()
            if model.remoteVideoTrack == nil {
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(accent)
                    Text("正在等机器人画面…")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                HStack(alignment: .bottom) {
                    Spacer(minLength: 0)
                    localPreview
                }
                .padding(.horizontal, 16)
                controlBar
            }
            .padding(.vertical, 10)
        }
        .onAppear {
            Orientation.lock(.portrait)
            if robot.videoPlaying {
                Task { await robot.stopVideo() }
            }
            // Boost only now: a video call may need the robot to hear someone
            // say 接听, and the boost suppresses its wake word.
            Task { await robot.beginCallBoost() }
            Task { await robot.refreshHealth() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && model.isInCall {
                Task { await robot.refreshHealth() }
            }
        }
        .onDisappear {
            Orientation.lock(.allButUpsideDown)
            Task { await robot.endCallBoost() }
        }
        .sheet(isPresented: $showLog) {
            NavigationStack {
                LogPane(lines: model.logs)
                    .padding(8)
                    .navigationTitle("日志")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("关闭") { showLog = false }
                        }
                    }
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.robotNickname)
                    .font(.headline)
                    .foregroundStyle(.white)
                CallTimer(since: model.connectedAt)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
            }
            Spacer(minLength: 0)
            if robot.connected {
                Text("\(robot.battery)%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
            }
            Button {
                showLog = true
            } label: {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 40, height: 40)
            }
        }
        .padding(.horizontal, 16)
    }

    private var localPreview: some View {
        Group {
            if model.localCameraOn && model.localVideoTrack != nil {
                RobotVideoView(track: model.localVideoTrack)
                    .frame(width: 104, height: 140)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.white.opacity(0.28), lineWidth: 1)
                    )
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(white: 0.18))
                    .frame(width: 104, height: 140)
                    .overlay(
                        Text("本机画面\n已关")
                            .font(.caption2)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white.opacity(0.6))
                    )
            }
        }
    }

    /// 官方原厂形态：三枚大圆键（关闭视频 / 挂断 / 关闭麦克风）+ 一排小胶囊。
    /// 以前是四个同尺寸胶囊，挂断和"切镜头"一样大，危险动作没有视觉权重差。
    private var controlBar: some View {
        VStack(spacing: 14) {
            HStack(spacing: 32) {
                roundKey(
                    icon: model.localCameraOn ? "video.slash.fill" : "video.fill",
                    label: model.localCameraOn ? "关闭视频" : "打开视频",
                    tint: ZTheme.brand
                ) {
                    model.setLocalCamera(on: !model.localCameraOn)
                }
                roundKey(
                    icon: "phone.down.fill",
                    label: "挂断",
                    tint: Color(red: 0.85, green: 0.19, blue: 0.16)
                ) {
                    model.hangup()
                }
                roundKey(
                    icon: model.micOn ? "mic.slash.fill" : "mic.fill",
                    label: model.micOn ? "关闭麦克风" : "打开麦克风",
                    tint: ZTheme.brand
                ) {
                    model.toggleMic()
                }
            }
            HStack(spacing: 8) {
                smallPill(
                    icon: model.speakerOn ? "speaker.wave.2.fill" : "speaker.slash.fill",
                    title: "扬声器",
                    on: model.speakerOn
                ) {
                    model.toggleSpeaker()
                }
                smallPill(
                    icon: "arrow.triangle.2.circlepath.camera",
                    title: "切镜头",
                    on: false
                ) {
                    model.switchLocalCamera()
                }
            }
        }
    }

    private func roundKey(
        icon: String,
        label: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 6) {
            Button(action: action) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 62, height: 62)
                    .background(tint, in: Circle())
            }
            .buttonStyle(.plain)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.8))
        }
    }

    private func smallPill(
        icon: String,
        title: String,
        on: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.caption2)
                Text(title).font(.caption2)
            }
            .foregroundStyle(.white.opacity(on ? 1 : 0.75))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.white.opacity(on ? 0.22 : 0.10), in: Capsule())
        }
        .buttonStyle(.plain)
    }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private func control(
        icon: String,
        label: String,
        on: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 18))
                Text(label)
                    .font(.system(size: 9))
            }
            .foregroundStyle(on ? accent : .white)
            .frame(width: 62, height: 52)
            .background(Color(white: 0.22), in: Capsule())
        }
    }
}

/// Read-only map. `/mapstart`, `/mapstop` and `/maprescan` are never called.
struct MapSheet: View {
    @EnvironmentObject private var robot: RobotService
    @EnvironmentObject private var more: MoreService
    @Environment(\.dismiss) private var dismiss

    @State private var note = ""
    @State private var confirmingStart = false
    @State private var confirmingStop = false

    private var stat: MapStatInfo { robot.mapStatInfo }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    mapCard
                    statusCard
                    if stat.errCode != 0 { errorCard }
                    if stat.running { runningCard } else { idleCard }
                    if !note.isEmpty {
                        Text(note)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding()
            }
            .navigationTitle("地图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        Task { await refreshAll() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .task { await refreshAll() }
        .alert("开始建图？", isPresented: $confirmingStart) {
            Button("开始", role: .destructive) { run("/mapstart") }
            Button("取消", role: .cancel) {}
        } message: {
            Text("建图期间机器人要走动。请先拔掉充电线、把地面清空、人在旁边看着。")
        }
        .alert("停止并保存？", isPresented: $confirmingStop) {
            Button("停止", role: .destructive) { run("/mapstop") }
            Button("取消", role: .cancel) {}
        } message: {
            Text("停止后这一版地图就定稿了，保存到机器人 /sdcard/.slammap。")
        }
    }

    // MARK: 地图

    private var mapCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let image = robot.mapImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .background(Color.black, in: RoundedRectangle(cornerRadius: 12))
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(.secondarySystemBackground))
                    .frame(height: 180)
                    .overlay {
                        Text(robot.mapMessage.isEmpty ? "还没有地图" : robot.mapMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding()
                    }
            }
            Text("配色按官方算法转换：灰=可走、白=墙、黑=未知。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: 状态

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(stat.summary)
                .font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)

            if let warn = stat.distanceText {
                HStack(spacing: 6) {
                    Image(systemName: stat.kfDistWarn ? "exclamationmark.triangle.fill" : "ruler")
                        .foregroundStyle(stat.kfDistWarn ? .red : .secondary)
                    Text(warn)
                        .font(.footnote)
                        .foregroundStyle(stat.kfDistWarn ? .red : .secondary)
                }
                if stat.kfDistWarn {
                    Text("官方要求：精准模式 1.5 米内就要打一个点，走太远图会糊。")
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
            } else {
                Text("这一轮还没打过点（打过点才会显示距离）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Image(systemName: "location.north.fill")
                    .rotationEffect(.radians(-stat.poseTheta))
                    .foregroundStyle(.blue)
                Text(String(format: "位姿 x %.2f · y %.2f · 朝向 %.0f° · 比例 %.1f",
                            stat.poseX, stat.poseY, stat.poseTheta * 180 / .pi, stat.poseScale))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Text("位姿是世界坐标（米）。地图上没画箭头 —— 我们没有地图原点，硬画会指错地方。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var errorCard: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text("建图出错 \(stat.errCode)").font(.callout.weight(.semibold))
                Text(stat.errText).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: 控制

    private var idleCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                confirmingStart = true
            } label: {
                Label("开始建图", systemImage: "map")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(robot.mapBusy)

            Text("开始后机器人不会自己走，也不会出声——所以要在这里让它动起来，或者直接用手机看家页的行走键带它走一圈。走一段（1.5 米内）就按一次「打点」，关键帧攒够了地图才会成形。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("房间列表 \(stat.planningCount) 个 · 建完要回来做标记与校正")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var runningCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button {
                    run("/mapmark")
                } label: {
                    Label("打点", systemImage: "mappin.and.ellipse")
                        .frame(maxWidth: .infinity)
                }
                Button {
                    run("/mapsub")
                } label: {
                    Label("新分区", systemImage: "square.split.2x1")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.bordered)
            .disabled(robot.mapBusy)

            Button(role: .destructive) {
                confirmingStop = true
            } label: {
                Label("完成并保存", systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(robot.mapBusy)

            if stat.driveArmed {
                movementCard
            } else {
                Text("要在这里遥控它走，先在遥控页打开「允许移动」总闸。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    /// 走动：点一下走 0.5 秒（机器人侧 Drive 有 1.2 秒看门狗 + 单次最长 3 秒）。
    private var movementCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("走动（点一下走一小步，随时可停）")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                ForEach([("f", "前"), ("b", "后"), ("l", "左"), ("r", "右")], id: \.0) { item in
                    Button(item.1) {
                        run("/mapmove", form: ["d": item.0], stopAfter: true)
                    }
                    .buttonStyle(.bordered)
                    .disabled(robot.mapBusy)
                }
                Button("停") {
                    run("/mapmove", form: ["d": "s"])
                }
                .buttonStyle(.borderedProminent)
                .disabled(robot.mapBusy)
            }
        }
    }

    // MARK: 动作

    private func refreshAll() async {
        await robot.loadMapStat()
        await robot.loadColoredMap()
    }

    private func run(_ path: String, form: [String: String] = [:], stopAfter: Bool = false) {
        Task {
            note = await robot.mapAction(path, form: form)
            // 【2026-12-10】建图开始/停止时机器人**一点反馈都没有**，
            // 只有角落里一行小字，用户会以为"点了没反应"。这里让它开口说一句。
            switch path {
            case "/mapstart":
                _ = await more.runSkill("say", text: "好，开始建图了。走远一点就按一下打点。")
            case "/mapstop":
                _ = await more.runSkill("say", text: "建图已停止并保存。")
            default:
                break
            }
            if stopAfter {
                try? await Task.sleep(nanoseconds: 500_000_000)
                _ = await robot.mapAction("/mapmove", form: ["d": "s"])
            }
        }
    }
}

/// Counts up from a start date. Used by both call screens and the waiting screen.
struct CallTimer: View {
    let since: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(Self.text(since: since, now: context.date))
        }
    }

    static func text(since: Date?, now: Date) -> String {
        guard let since else { return "00:00" }
        let total = max(0, Int(now.timeIntervalSince(since)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
