import SwiftUI
import WebRTC

/// Official Zenbo Master remote-control layout, copied from the 2.1.18 assets:
/// black screen, round move stick on the left, round head stick on the right,
/// action bar along the bottom. Geometry follows the 2405x1013 control screen.
struct CallScreen: View {
    @EnvironmentObject private var model: HomecamModel
    @EnvironmentObject private var robot: RobotService
    @Environment(\.scenePhase) private var scenePhase
    @State private var showLog = false
    @State private var showMap = false
    @State private var showSpeak = false
    @State private var speakText = ""
    @State private var confirmCharge = false
    @State private var moveKey: String?
    @State private var headKey: String?

    private let accent = Color(red: 0 / 255, green: 165 / 255, blue: 248 / 255)

    var body: some View {
        GeometryReader { geo in
            let pad = min(geo.size.height * 0.34, geo.size.width * 0.17)
            ZStack {
                Color.black.ignoresSafeArea()
                RobotVideoView(track: model.remoteVideoTrack)
                    .ignoresSafeArea()
                if model.remoteVideoTrack == nil {
                    ProgressView()
                        .tint(accent)
                }
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(0.55), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 96)
                    Spacer(minLength: 0)
                    LinearGradient(colors: [.clear, .black.opacity(0.55)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 96)
                }
                .allowsHitTesting(false)
                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 0)
                    HStack(alignment: .center, spacing: 0) {
                        moveStick(size: pad)
                        Spacer(minLength: 0)
                        headStick(size: pad)
                    }
                    .padding(.horizontal, geo.size.width * 0.03)
                    Spacer(minLength: 0)
                    if model.videoStats.ready {
                        Text(model.videoStats.summary)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.7))
                            .padding(.bottom, 4)
                    }
                    bottomBar
                }
                .padding(.vertical, 6)
            }
        }
        .background(Color.black)
        .onAppear {
            Orientation.lock(.landscape)
            // A Bilibili video left running on the robot eats its CPU and makes
            // the call lag, so shut it down before driving.
            if robot.videoPlaying {
                Task { await robot.stopVideo() }
            }
            Task { await robot.beginCallBoost() }
            Task { await robot.refreshHealth() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && model.isInCall {
                Orientation.lock(.landscape)
            }
        }
        .onDisappear {
            Orientation.lock(.allButUpsideDown)
            model.releaseMove()
            model.releaseHead()
            Task { await robot.endCallBoost() }
            // 【2026-12-14 第二次修正】这里上一版写的是 `model.disconnect()`，错在那个函数
            // 会把**整条假云端连接**也掐掉（phase → .idle）。表现就是：挂断后看家页显示
            // 「未连接」，必须进详情手动点一次「连接」才能再用。
            // 正确做法是只结束这一通通话、保留云端会话 —— `hangup()` 正好做这件事
            // （发 hangup、关媒体、stage → .idle，phase 回到 .authenticated）。
            // 已经手动挂断过就不重复发：机器人刚挂断后会短暂把来电方当忙线。
            if model.isInCall { model.hangup() }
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
        .sheet(isPresented: $showMap) {
            MapSheet()
        }
        .alert("喊话", isPresented: $showSpeak) {
            TextField("要让机器人说的话", text: $speakText)
            Button("发送") {
                model.speakOut(speakText)
                speakText = ""
            }
            Button("取消", role: .cancel) { speakText = "" }
        } message: {
            Text("机器人会用它的喇叭说出这句话。")
        }
        .confirmationDialog("让机器人回充电座？", isPresented: $confirmCharge, titleVisibility: .visible) {
            Button("回充电座", role: .destructive) {
                model.backToCharger()
            }
            Button("取消回充") {
                model.cancelBackToCharger()
            }
            Button("先不动", role: .cancel) {}
        } message: {
            Text("机器人会自己开回充电座，路上有人或东西时不要用。")
        }
    }

    // MARK: - Top

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                model.hangup()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button {
                    showMap = true
                } label: {
                    pill("地图", icon: "map", active: false)
                }
                Button {
                    model.switchCallStyle(to: .homeCamera)
                } label: {
                    pill("远程遥控", icon: "dot.radiowaves.left.and.right",
                         active: model.settings.callStyle == .homeCamera)
                }
                Button {
                    model.switchCallStyle(to: .videoCall)
                } label: {
                    pill("双向视频", icon: "video",
                         active: model.settings.callStyle == .videoCall)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                CallTimer(since: model.connectedAt)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
                if robot.connected {
                    HStack(spacing: 2) {
                        Image(systemName: robot.charging ? "bolt.fill" : "battery.75")
                            .font(.caption2)
                        Text("\(robot.battery)%")
                            .font(.caption.monospacedDigit())
                    }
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
        }
        .padding(.horizontal, 8)
    }

    private func pill(_ title: String, icon: String, active: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption2)
            Text(title)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(active ? accent : Color(white: 0.72))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(white: 0.22), in: Capsule())
        .overlay(
            Capsule().stroke(active ? accent.opacity(0.85) : Color.clear, lineWidth: 1)
        )
    }

    // MARK: - Sticks

    /// 【2026-12-14】屏幕左右 ↔ 机器人左右
    ///
    /// 真机反馈（横屏竖屏一样，不是旋转错觉）：机身拖左走右、拖右走左。
    /// 对照官方源码：命令名本身是「机器人自己那一侧」（`body_left_event_down` /
    /// `head_left_event_down`），与用户盯着画面时的左右相反。
    ///
    /// 【2026-12-15】实测把两者一起取反后：**机身正了、转头反而反了** —— 两者语义不同，
    /// 拆成两个独立常量，互不影响：
    ///   - flipBodyX = true  机身取反（实测正确）
    ///   - flipHeadX = false 转头不取反（实测正确）
    private let flipBodyX = true
    private let flipHeadX = false

    private func bodyAxis(_ v: CGVector) -> CGVector {
        flipBodyX ? CGVector(dx: -v.dx, dy: v.dy) : v
    }

    private func headAxis(_ v: CGVector) -> CGVector {
        flipHeadX ? CGVector(dx: -v.dx, dy: v.dy) : v
    }

    private func moveStick(size: CGFloat) -> some View {
        JoystickPad(size: size, centerIcon: "arrow.up.and.down.and.arrow.left.and.right",
                    onVector: { vector in handleMove(vector) },
                    onEnd: { endMove() })
    }

    private func headStick(size: CGFloat) -> some View {
        VStack(spacing: 10) {
            Button {
                model.resetHead()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: size * 0.30, height: size * 0.30)
                    .background(Color(white: 0.22), in: Circle())
            }
            JoystickPad(size: size, centerIcon: "face.smiling",
                        onVector: { vector in handleHead(vector) },
                        onEnd: { endHead() })
        }
    }

    private func handleMove(_ raw: CGVector) {
        // 屏幕坐标 → 机器人坐标（机身水平取反，见 bodyAxis）
        let vector = bodyAxis(raw)
        guard let command = moveCommand(vector) else {
            endMove()
            return
        }
        let magnitude = sqrt(vector.dx * vector.dx + vector.dy * vector.dy)
        let fast = magnitude > 0.70
        let key = command.0 + (fast ? "+" : "-")
        guard key != moveKey else { return }
        moveKey = key
        model.drive(command.0, slow: command.1, fast: command.2, fastMode: fast)
    }

    private func endMove() {
        guard moveKey != nil else { return }
        moveKey = nil
        model.releaseMove()
    }

    private func handleHead(_ raw: CGVector) {
        // 转头：实测不取反（见 headAxis）
        let vector = headAxis(raw)
        let magnitude = sqrt(vector.dx * vector.dx + vector.dy * vector.dy)
        guard magnitude > 0.25 else {
            endHead()
            return
        }
        let key: String
        if abs(vector.dy) >= abs(vector.dx) {
            key = vector.dy < 0 ? DataChannelCommands.Head.up : DataChannelCommands.Head.down
        } else {
            key = vector.dx < 0 ? DataChannelCommands.Head.left : DataChannelCommands.Head.right
        }
        guard key != headKey else { return }
        if headKey != nil {
            model.releaseHead()
        }
        headKey = key
        model.holdHead(key)
    }

    private func endHead() {
        guard headKey != nil else { return }
        headKey = nil
        model.releaseHead()
    }

    private func moveCommand(
        _ vector: CGVector
    ) -> (String, DataChannelCommands.Velocity, DataChannelCommands.Velocity)? {
        let magnitude = sqrt(vector.dx * vector.dx + vector.dy * vector.dy)
        guard magnitude > 0.25 else { return nil }
        let x = vector.dx
        let y = vector.dy
        let diagonal: CGFloat = 0.40

        if abs(y) >= abs(x) {
            if y < 0 {
                if x > diagonal {
                    return (DataChannelCommands.Body.forwardRight,
                            DataChannelCommands.Speed.forwardRightSlow,
                            DataChannelCommands.Speed.forwardRightFast)
                }
                if x < -diagonal {
                    return (DataChannelCommands.Body.forwardLeft,
                            DataChannelCommands.Speed.forwardLeftSlow,
                            DataChannelCommands.Speed.forwardLeftFast)
                }
                return (DataChannelCommands.Body.forward,
                        DataChannelCommands.Speed.forwardSlow,
                        DataChannelCommands.Speed.forwardFast)
            }
            if x > diagonal {
                return (DataChannelCommands.Body.backwardRight,
                        DataChannelCommands.Speed.backwardRightSlow,
                        DataChannelCommands.Speed.backwardRightFast)
            }
            if x < -diagonal {
                return (DataChannelCommands.Body.backwardLeft,
                        DataChannelCommands.Speed.backwardLeftSlow,
                        DataChannelCommands.Speed.backwardLeftFast)
            }
            return (DataChannelCommands.Body.backward,
                    DataChannelCommands.Speed.backwardSlow,
                    DataChannelCommands.Speed.backwardFast)
        }

        if x > 0 {
            if y < -diagonal {
                return (DataChannelCommands.Body.forwardRight,
                        DataChannelCommands.Speed.forwardRightSlow,
                        DataChannelCommands.Speed.forwardRightFast)
            }
            if y > diagonal {
                return (DataChannelCommands.Body.backwardRight,
                        DataChannelCommands.Speed.backwardRightSlow,
                        DataChannelCommands.Speed.backwardRightFast)
            }
            return (DataChannelCommands.Body.right,
                    DataChannelCommands.Speed.rightSlow,
                    DataChannelCommands.Speed.rightFast)
        }
        if y < -diagonal {
            return (DataChannelCommands.Body.forwardLeft,
                    DataChannelCommands.Speed.forwardLeftSlow,
                    DataChannelCommands.Speed.forwardLeftFast)
        }
        if y > diagonal {
            return (DataChannelCommands.Body.backwardLeft,
                    DataChannelCommands.Speed.backwardLeftSlow,
                    DataChannelCommands.Speed.backwardLeftFast)
        }
        return (DataChannelCommands.Body.left,
                DataChannelCommands.Speed.leftSlow,
                DataChannelCommands.Speed.leftFast)
    }

    // MARK: - Bottom

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if let notice = model.robotNotice {
                Text(notice)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.65), in: Capsule())
                    .overlay(Capsule().stroke(Color.orange.opacity(0.8), lineWidth: 1))
            }
            if !model.dataChannelReady {
                Text("数据通道还没开，遥控和工具条都发不出去")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.6), in: Capsule())
            }
            HStack(spacing: 8) {
                tool(model.micOn ? "mic.fill" : "mic.slash.fill",
                     label: "麦克风", on: model.micOn) {
                    model.toggleMic()
                }
                tool(model.speakerOn ? "speaker.wave.2.fill" : "speaker.slash.fill",
                     label: "扬声器", on: model.speakerOn) {
                    model.toggleSpeaker()
                }
                tool("camera.fill", label: "拍照", on: false) {
                    model.takePicture()
                }
                tool("hand.raised.fill", label: "停止", on: false) {
                    endMove()
                    endHead()
                    model.releaseMove()
                }
                tool("text.bubble.fill", label: "喊话", on: false) {
                    showSpeak = true
                }
                tool(model.recording ? "stop.circle.fill" : "record.circle",
                     label: model.recording ? "停止录" : "录像",
                     on: model.recording) {
                    model.toggleRecord()
                }
                tool("powerplug.fill", label: "回充", on: false) {
                    confirmCharge = true
                }
                tool(model.fastMove ? "hare.fill" : "tortoise.fill",
                     label: "快慢", on: model.fastMove) {
                    model.toggleFastMove()
                }
                Spacer(minLength: 8)
                Button {
                    model.hangup()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "phone.down.fill")
                        Text("挂断")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 13)
                    .background(Color(red: 0.78, green: 0.18, blue: 0.16), in: Capsule())
                }
            }
        }
        .padding(.horizontal, 12)
    }

    private func tool(
        _ icon: String,
        label: String,
        on: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 17))
                if model.recording, label == "停止录" {
                    CallTimer(since: model.recordStartedAt)
                        .font(.system(size: 8).monospacedDigit())
                } else {
                    Text(label)
                        .font(.system(size: 9))
                }
            }
            .foregroundStyle(on ? accent : .white)
            // UI v2：54×50 → 56×52，保证触控区不小于 44。
            .frame(width: 56, height: 52)
            .background(Color(white: 0.22), in: Capsule())
        }
    }
}

/// The official remote-control page is landscape only. Rotate into landscape
/// while the call screen is up, and restore afterwards.
enum Orientation {
    static func lock(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
    }
}

enum PadDirection: String, CaseIterable, Hashable {
    case up, down, left, right

    var symbol: String {
        switch self {
        case .up: return "chevron.up"
        case .down: return "chevron.down"
        case .left: return "chevron.left"
        case .right: return "chevron.right"
        }
    }

    func offset(size: CGFloat) -> CGSize {
        let distance = size * 0.32
        switch self {
        case .up: return CGSize(width: 0, height: -distance)
        case .down: return CGSize(width: 0, height: distance)
        case .left: return CGSize(width: -distance, height: 0)
        case .right: return CGSize(width: distance, height: 0)
        }
    }
}

/// A real stick: press anywhere and drag in any direction. The knob follows the
/// finger, and the vector comes back normalised to -1...1 so the caller can pick
/// eight directions plus a slow or fast speed.
struct JoystickPad: View {
    let size: CGFloat
    let centerIcon: String
    let onVector: (CGVector) -> Void
    let onEnd: () -> Void

    @State private var knob: CGSize = .zero
    @State private var active = false

    private let accent = Color(red: 0 / 255, green: 120 / 255, blue: 200 / 255)

    var body: some View {
        let limit = size * 0.30
        ZStack {
            Circle()
                .fill(Color(white: 0.28))
            Circle()
                .stroke(Color.white.opacity(0.07), lineWidth: 2)
            ForEach(PadDirection.allCases, id: \.self) { direction in
                Image(systemName: direction.symbol)
                    .font(.system(size: size * 0.10, weight: .bold))
                    .foregroundStyle(active ? Color.white : Color(white: 0.80))
                    .offset(direction.offset(size: size))
            }
            Circle()
                .fill(accent)
                .frame(width: size * 0.42, height: size * 0.42)
                .overlay(
                    Image(systemName: centerIcon)
                        .font(.system(size: size * 0.15, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.95))
                )
                .offset(knob)
                .shadow(color: .black.opacity(0.35), radius: active ? 8 : 3, y: 2)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    active = true
                    let translation = value.translation
                    let distance = sqrt(translation.width * translation.width
                                        + translation.height * translation.height)
                    let clamped = min(distance, limit)
                    let angle = atan2(translation.height, translation.width)
                    knob = CGSize(width: cos(angle) * clamped, height: sin(angle) * clamped)
                    onVector(CGVector(dx: cos(angle) * clamped / limit,
                                      dy: sin(angle) * clamped / limit))
                }
                .onEnded { _ in
                    active = false
                    knob = .zero
                    onEnd()
                }
        )
    }
}

struct RobotVideoView: UIViewRepresentable {
    let track: RTCVideoTrack?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView(frame: .zero)
        view.videoContentMode = .scaleAspectFit
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: RTCMTLVideoView, context: Context) {
        context.coordinator.attach(track, to: uiView)
    }

    final class Coordinator {
        private var track: RTCVideoTrack?

        func attach(_ track: RTCVideoTrack?, to view: RTCMTLVideoView) {
            guard self.track !== track else { return }
            self.track?.remove(view)
            self.track = track
            track?.add(view)
        }
    }
}
