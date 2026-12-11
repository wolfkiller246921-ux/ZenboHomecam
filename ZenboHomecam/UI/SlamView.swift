import SwiftUI

/// 建图页：地图 + 方向盘 + 打点/新房间。
///
/// 这是第一版骨架，先把「能连上、能走、能看到地图」跑通；
/// 房间命名/多地图管理/标注留到下一轮。
struct SlamView: View {
    @EnvironmentObject private var robot: RobotService
    @EnvironmentObject private var slam: SlamService
    @Environment(\.dismiss) private var dismiss

    @State private var confirmStop = false

    private let padSize: CGFloat = 132

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                statusBar
                mapArea
                controls
                logBar
            }
            .navigationTitle("建图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        if slam.stage == .ready {
                            confirmStop = true
                        } else {
                            slam.stop()
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(slam.isReady ? "结束" : "开始") {
                        if slam.isReady {
                            confirmStop = true
                        } else {
                            slam.start(host: robot.host, port: robot.port, password: robot.password)
                        }
                    }
                }
            }
            .alert("结束建图？", isPresented: $confirmStop) {
                Button("结束", role: .destructive) {
                    slam.stop()
                    dismiss()
                }
                Button("继续建图", role: .cancel) { }
            } message: {
                Text("结束后机器人会回到桌面。已经扫到的地图仍在机器人里，下次可以继续。")
            }
            .onDisappear {
                // 页面被划走也要收干净，否则会话残留在机器人里会让遥控失效。
                if slam.isReady { slam.stop() }
            }
        }
    }

    // MARK: - 状态条

    private var statusBar: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(slam.isReady ? Color.green : (slam.stage.isBusy ? Color.orange : Color.secondary))
                .frame(width: 8, height: 8)
            Text(slam.stage.text)
                .font(.callout.weight(.medium))
            Spacer()
            if let battery = slam.battery {
                Text("电量 \(battery)%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if slam.pose.valid {
                Text(String(format: "%.1f, %.1f", slam.pose.x, slam.pose.y))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - 地图

    private var mapArea: some View {
        ZStack {
            Color.black.opacity(0.03)
            if let image = slam.mapImage {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .padding(12)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "map")
                        .font(.system(size: 32))
                        .foregroundStyle(.tertiary)
                    Text(slam.isReady ? "还没有地图，先点「扫描」让它转一圈" : "点右上角「开始」")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
    }

    // MARK: - 控件

    private var controls: some View {
        HStack(alignment: .center, spacing: 20) {
            directionPad
            VStack(spacing: 10) {
                Button {
                    slam.markPoint()
                } label: {
                    Label("打点", systemImage: "mappin.and.ellipse")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!slam.isReady)

                Button {
                    slam.newRoom()
                } label: {
                    Label("新房间", systemImage: "square.split.2x1")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!slam.isReady)
            }
            .frame(maxWidth: 150)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
    }

    private var directionPad: some View {
        VStack(spacing: 6) {
            holdButton("往上走", "chevron.up", "forward")
            HStack(spacing: 6) {
                holdButton("左转", "arrow.uturn.left", "left")
                holdButton("右转", "arrow.uturn.right", "right")
            }
            holdButton("往后退", "chevron.down", "backward")
        }
    }

    /// 官方是 `body_*_event_down` / `up` 成对：按下开始走、松手立刻停。
    ///
    /// 【2026-12-11】原来四个方向共用一个 `isPressed`，按"左转"时"往上走"也会
    /// 被当成已按下，松手还会互相发 up。改成记"当前是哪个方向按着"，只允许一个。
    private func holdButton(_ title: String, _ icon: String, _ dir: String) -> some View {
        Image(systemName: icon)
            .font(.system(size: 18, weight: .semibold))
            .frame(width: 46, height: 46)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.secondary.opacity(slam.isReady ? 0.12 : 0.06))
            )
            .foregroundStyle(slam.isReady ? Color.primary : Color.secondary)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard pressedDir == nil else { return }
                        pressedDir = dir
                        slam.hold(dir, down: true)
                    }
                    .onEnded { _ in
                        guard pressedDir == dir else { return }
                        pressedDir = nil
                        slam.hold(dir, down: false)
                    }
            )
            .accessibilityLabel(title)
    }

    @State private var pressedDir: String?

    // MARK: - 日志

    private var logBar: some View {
        ScrollView {
            Text(slam.logText)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
        .frame(height: 76)
    }
}
