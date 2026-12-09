import SwiftUI
import WebRTC

/// Official Zenbo Master remote-control layout, copied from the 2.1.18 assets:
/// black screen, round move pad on the left, round head pad on the right,
/// action bar along the bottom. Geometry follows the 2405x1013 control screen:
/// pads are 312/2405 of the width, the bottom bar is 157/1013 of the height.
struct CallScreen: View {
    @EnvironmentObject private var model: HomecamModel
    @State private var showLog = false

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
                        movePad(size: pad)
                        Spacer(minLength: 0)
                        headPad(size: pad)
                    }
                    .padding(.horizontal, geo.size.width * 0.03)
                    Spacer(minLength: 0)
                    bottomBar
                }
                .padding(.vertical, 6)
            }
        }
        .background(Color.black)
        .onAppear { Orientation.lock(.landscape) }
        .onDisappear { Orientation.lock(.allButUpsideDown) }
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

    // MARK: - Top

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                model.hangup()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                pill("远程遥控", icon: "dot.radiowaves.left.and.right", active: true)
                pill("双向视频", icon: "video", active: false)
            }
            Spacer(minLength: 0)
            Button {
                showLog = true
            } label: {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 44, height: 44)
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

    // MARK: - Pads

    private func movePad(size: CGFloat) -> some View {
        RoundPad(size: size, centerIcon: "arrow.up.and.down.and.arrow.left.and.right") { direction in
            let pair = movePair(direction)
            model.holdMove(pair.0, slow: pair.1, fast: pair.2)
        } onUp: {
            model.releaseMove()
        }
    }

    private func headPad(size: CGFloat) -> some View {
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
            RoundPad(size: size, centerIcon: "face.smiling") { direction in
                switch direction {
                case .up: model.holdHead(DataChannelCommands.Head.up)
                case .down: model.holdHead(DataChannelCommands.Head.down)
                case .left: model.holdHead(DataChannelCommands.Head.left)
                case .right: model.holdHead(DataChannelCommands.Head.right)
                }
            } onUp: {
                model.releaseHead()
            }
        }
    }

    private func movePair(
        _ direction: PadDirection
    ) -> (String, DataChannelCommands.Velocity, DataChannelCommands.Velocity) {
        switch direction {
        case .up:
            return (DataChannelCommands.Body.forward,
                    DataChannelCommands.Speed.forwardSlow,
                    DataChannelCommands.Speed.forwardFast)
        case .down:
            return (DataChannelCommands.Body.backward,
                    DataChannelCommands.Speed.backwardSlow,
                    DataChannelCommands.Speed.backwardFast)
        case .left:
            return (DataChannelCommands.Body.left,
                    DataChannelCommands.Speed.leftSlow,
                    DataChannelCommands.Speed.leftFast)
        case .right:
            return (DataChannelCommands.Body.right,
                    DataChannelCommands.Speed.rightSlow,
                    DataChannelCommands.Speed.rightFast)
        }
    }

    // MARK: - Bottom

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Button {
                model.takePicture()
            } label: {
                Image(systemName: "camera.fill")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 52)
                    .background(Color(white: 0.22), in: Capsule())
            }
            Button {
                model.toggleFastMove()
            } label: {
                Image(systemName: model.fastMove ? "hare.fill" : "tortoise.fill")
                    .font(.title3)
                    .foregroundStyle(model.fastMove ? accent : .white)
                    .frame(width: 64, height: 52)
                    .background(Color(white: 0.22), in: Capsule())
            }
            Text(model.dataChannelReady ? "已遥控 · 数据通道已开" : "连接中…")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.75))
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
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
                .padding(.vertical, 14)
                .background(Color(red: 0.78, green: 0.18, blue: 0.16), in: Capsule())
            }
        }
        .padding(.horizontal, 14)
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
        let distance = size * 0.30
        switch self {
        case .up: return CGSize(width: 0, height: -distance)
        case .down: return CGSize(width: 0, height: distance)
        case .left: return CGSize(width: -distance, height: 0)
        case .right: return CGSize(width: distance, height: 0)
        }
    }
}

/// Round pad with four press-and-hold chevrons around a coloured hub.
struct RoundPad: View {
    let size: CGFloat
    let centerIcon: String
    let onDown: (PadDirection) -> Void
    let onUp: () -> Void

    @State private var active: PadDirection?

    private let accent = Color(red: 0 / 255, green: 120 / 255, blue: 200 / 255)

    var body: some View {
        ZStack {
            Circle()
                .fill(Color(white: 0.28))
            Circle()
                .stroke(Color.white.opacity(0.07), lineWidth: 2)
            Circle()
                .fill(accent)
                .frame(width: size * 0.42, height: size * 0.42)
                .overlay(
                    Image(systemName: centerIcon)
                        .font(.system(size: size * 0.15, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.95))
                )
            ForEach(PadDirection.allCases, id: \.self) { direction in
                chevron(direction)
            }
        }
        .frame(width: size, height: size)
    }

    private func chevron(_ direction: PadDirection) -> some View {
        Image(systemName: direction.symbol)
            .font(.system(size: size * 0.10, weight: .bold))
            .foregroundStyle(active == direction ? Color.white : Color(white: 0.80))
            .frame(width: size * 0.30, height: size * 0.30)
            .contentShape(Rectangle())
            .offset(direction.offset(size: size * 1.05))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard active != direction else { return }
                        active = direction
                        onDown(direction)
                    }
                    .onEnded { _ in
                        guard active == direction else { return }
                        active = nil
                        onUp()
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
