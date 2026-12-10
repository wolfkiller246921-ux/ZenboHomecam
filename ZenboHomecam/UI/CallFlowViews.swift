import Foundation
import SwiftUI
import UIKit
import WebRTC

/// Shown from the moment `call` is emitted until the picture actually arrives.
/// The old build jumped straight to a full-screen spinner here, which looked
/// like a freeze whenever the robot refused the call.
struct DialingScreen: View {
    @EnvironmentObject private var model: HomecamModel

    private let accent = Color(red: 0 / 255, green: 165 / 255, blue: 248 / 255)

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

    private let accent = Color(red: 0 / 255, green: 165 / 255, blue: 248 / 255)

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

    private var controlBar: some View {
        HStack(spacing: 10) {
            control(icon: model.micOn ? "mic.fill" : "mic.slash.fill",
                    label: "麦克风", on: model.micOn) {
                model.toggleMic()
            }
            control(icon: model.speakerOn ? "speaker.wave.2.fill" : "speaker.slash.fill",
                    label: "扬声器", on: model.speakerOn) {
                model.toggleSpeaker()
            }
            control(icon: "arrow.triangle.2.circlepath.camera",
                    label: "切镜头", on: false) {
                model.switchLocalCamera()
            }
            control(icon: model.localCameraOn ? "video.fill" : "video.slash.fill",
                    label: "本机画面", on: model.localCameraOn) {
                model.setLocalCamera(on: !model.localCameraOn)
            }
            Spacer(minLength: 0)
            Button {
                model.hangup()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "phone.down.fill")
                    Text("挂断")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .padding(.vertical, 15)
                .background(Color(red: 0.78, green: 0.18, blue: 0.16), in: Capsule())
            }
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
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let image = robot.mapImage {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    }
                    if !robot.mapMessage.isEmpty {
                        Text(robot.mapMessage)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    if !robot.mapRaw.isEmpty {
                        Text(robot.mapRaw)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Button("重新读取") {
                        Task { await robot.loadMap() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
            }
            .navigationTitle("地图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .task {
            await robot.loadMap()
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
