import SwiftUI
import WebRTC

/// Press-and-hold pads. They stay outside any scrolling container so the
/// finger-up event is not stolen by a scroll view.
struct ControlPads: View {
    @EnvironmentObject private var model: HomecamModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("快速行走", isOn: $model.fastMove)
                .font(.subheadline)
            HStack(alignment: .top, spacing: 16) {
                headPad
                movePad
            }
            Text(model.dataChannelReady ? "数据通道已开。按住才动，松开就停。" : "数据通道还没开。画面出来后才能转头和行走。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("不要同时打开 8765 看家，相机会被占住。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var headPad: some View {
        VStack(spacing: 6) {
            Text("转头").font(.caption.weight(.semibold))
            HoldButton(title: "上") {
                model.holdHead(DataChannelCommands.Head.up)
            } onUp: {
                model.releaseHead()
            }
            HStack(spacing: 6) {
                HoldButton(title: "左") {
                    model.holdHead(DataChannelCommands.Head.left)
                } onUp: {
                    model.releaseHead()
                }
                HoldButton(title: "右") {
                    model.holdHead(DataChannelCommands.Head.right)
                } onUp: {
                    model.releaseHead()
                }
            }
            HoldButton(title: "下") {
                model.holdHead(DataChannelCommands.Head.down)
            } onUp: {
                model.releaseHead()
            }
        }
    }

    private var movePad: some View {
        VStack(spacing: 6) {
            Text("行走").font(.caption.weight(.semibold))
            HStack(spacing: 6) {
                move("左前", DataChannelCommands.Body.forwardLeft, DataChannelCommands.Speed.forwardLeftSlow, DataChannelCommands.Speed.forwardLeftFast)
                move("前", DataChannelCommands.Body.forward, DataChannelCommands.Speed.forwardSlow, DataChannelCommands.Speed.forwardFast)
                move("右前", DataChannelCommands.Body.forwardRight, DataChannelCommands.Speed.forwardRightSlow, DataChannelCommands.Speed.forwardRightFast)
            }
            HStack(spacing: 6) {
                move("左", DataChannelCommands.Body.left, DataChannelCommands.Speed.leftSlow, DataChannelCommands.Speed.leftFast)
                move("右", DataChannelCommands.Body.right, DataChannelCommands.Speed.rightSlow, DataChannelCommands.Speed.rightFast)
            }
            HStack(spacing: 6) {
                move("左后", DataChannelCommands.Body.backwardLeft, DataChannelCommands.Speed.backwardLeftSlow, DataChannelCommands.Speed.backwardLeftFast)
                move("后", DataChannelCommands.Body.backward, DataChannelCommands.Speed.backwardSlow, DataChannelCommands.Speed.backwardFast)
                move("右后", DataChannelCommands.Body.backwardRight, DataChannelCommands.Speed.backwardRightSlow, DataChannelCommands.Speed.backwardRightFast)
            }
        }
    }

    private func move(
        _ title: String,
        _ key: String,
        _ slow: DataChannelCommands.Velocity,
        _ fast: DataChannelCommands.Velocity
    ) -> some View {
        HoldButton(title: title) {
            model.holdMove(key, slow: slow, fast: fast)
        } onUp: {
            model.releaseMove()
        }
    }
}

struct HoldButton: View {
    let title: String
    let onDown: () -> Void
    let onUp: () -> Void
    @State private var holding = false

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(holding ? Color.white : Color.primary)
            .background(holding ? Color.orange : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !holding else { return }
                        holding = true
                        onDown()
                    }
                    .onEnded { _ in
                        guard holding else { return }
                        holding = false
                        onUp()
                    }
            )
            .onDisappear {
                if holding {
                    holding = false
                    onUp()
                }
            }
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
