import SwiftUI

/// 建图页：地图（含机器人位置与朝向）+ 方向盘 + 扫描/打点。
///
/// 对照 `_homecam/设计/建图界面规格书-20261212.md`（官方 6 个界面已全部解出）做的**过渡版本**：
/// 布局仍是普通 SwiftUI，还没照官方的"视频全屏 + −45° 方向盘 + 障碍条"重排。
///
/// **官方有、这里还没做的**（不是漏了，是排在视觉复刻那一轮）：
/// - 视频全屏背景、3 米线、150~300cm 刻度
/// - 障碍条 `safebar`：数据源**已确认**（机器人 `isStartDetectDistance` + `current_distance`），
///   素材已备好在 `_homecam/素材-建图/01-障碍条/`
/// - 精确 / 普通模式按钮：已确认**不用做**（只改本地"打点太密"的提示阈值 1.5m→3.0m）
/// - 罗盘转盘：已拆清（人工拖指针 + atan2，无传感器），见 `2026-12-11-建图链路与语音机制.md` 5.7
/// - 扫描进度百分比、完成→命名→保存
///
/// ⚠️ 本页**不要**再套 `NavigationStack`：入口是 `MoreTab` 里的 `NavigationLink`，外层已有栈。
struct SlamView: View {
    @EnvironmentObject private var robot: RobotService
    @EnvironmentObject private var slam: SlamService
    @Environment(\.dismiss) private var dismiss

    @State private var confirmStop = false
    /// 当前按着哪个方向。四个键共用一套手势，靠它保证一次只走一个方向。
    @State private var pressedDir: String?

    var body: some View {
        // 不套 NavigationStack：外层 MoreTab 已有栈，套了会双层标题栏、dismiss 行为不定。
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
                    if slam.isReady {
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
            // 原文案写的是"已经扫到的地图仍在机器人里，下次可以继续"，**这是错的**：
            // 官方建图会话一 onCreate 就清 `/sdcard/.slammap`，中途退出＝旧图已删、新图未存。
            Text("结束后机器人会回到桌面。注意：建图一进入就会清空机器人上的旧地图，中途退出不会保留这次扫的内容。")
        }
        .onDisappear {
            // 页面被划走也要收干净，否则会话残留在机器人里会让遥控失效。
            if slam.isReady { slam.stop() }
        }
    }

    // MARK: - 状态条

    private var statusBar: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(slam.isReady ? Color.green
                      : (slam.stage.isBusy ? Color.orange : Color.secondary))
                .frame(width: 8, height: 8)
            Text(slam.stage.text)
                .font(.callout.weight(.medium))
                .lineLimit(1)
            Spacer()
            if slam.charging {
                Image(systemName: "bolt.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if let battery = slam.battery {
                Text("\(battery)%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(slam.batteryLow ? Color.red : Color.secondary)
            }
            if let d = slam.distanceFromLastWaypoint {
                Text(String(format: "距上点 %.1fm", d))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            // 子图数只用来验证"四步握手通没通"：>0 说明 sync_data_size 回了、子图收到了。
            if !slam.submaps.isEmpty {
                Text("\(slam.submaps.count) 张子图")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - 地图

    private var mapArea: some View {
        GeometryReader { geo in
            mapCanvas(geo.size)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
    }

    private func mapCanvas(_ box: CGSize) -> some View {
        ZStack {
            if let image = slam.mapImage {
                mapLayer(image, box: box)
            } else {
                emptyHint
            }
        }
    }

    private func mapLayer(_ image: UIImage, box: CGSize) -> some View {
        let fit = fittedRect(image: image, in: box)
        return ZStack(alignment: .topLeading) {
            Image(uiImage: image)
                .resizable()
                .interpolation(.none)
                .frame(width: fit.width, height: fit.height)
                .position(x: fit.midX, y: fit.midY)

            ForEach(slam.waypoints) { wp in
                waypointDot(wp, fit: fit, image: image)
            }

            if slam.pose.valid {
                robotDot(fit: fit, image: image)
            }

            scaleBar(fit: fit, image: image)
        }
    }

    private var emptyHint: some View {
        VStack(spacing: 8) {
            Image(systemName: "map")
                .font(.system(size: 32))
                .foregroundStyle(.tertiary)
            Text(slam.isReady ? "还没有地图，先按下面的「扫描打点」" : "点右上角「开始」")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// 等比铺满后的实际矩形（居中留边）。
    private func fittedRect(image: UIImage, in box: CGSize) -> CGRect {
        let iw = image.size.width
        let ih = image.size.height
        guard iw > 0, ih > 0, box.width > 0, box.height > 0 else { return .zero }
        let scale = min(box.width / iw, box.height / ih)
        let w = iw * scale
        let h = ih * scale
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }

    /// 米坐标 → 屏幕坐标。
    ///
    /// 机器人给的 `current_position_x/y` 是米，乘 `scale_from_meter_to_pixel` 才是图上像素；
    /// 官方把 Y 翻过来（`bitmapCopy.getHeight() - pointF.y`），这里跟着翻。
    private func screenPoint(x: Double, y: Double, fit: CGRect, image: UIImage) -> CGPoint {
        let iw = max(Double(image.size.width), 1)
        let ih = max(Double(image.size.height), 1)
        let px = x * slam.pose.scale
        let py = y * slam.pose.scale
        return CGPoint(
            x: fit.minX + fit.width * CGFloat(px / iw),
            y: fit.minY + fit.height - fit.height * CGFloat(py / ih)
        )
    }

    private func robotDot(fit: CGRect, image: UIImage) -> some View {
        let p = screenPoint(x: slam.pose.x, y: slam.pose.y, fit: fit, image: image)
        return ZStack {
            Circle()
                .fill(Color.accentColor.opacity(0.9))
                .frame(width: 20, height: 20)
            Image(systemName: "location.north.fill")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                // 官方：matrix2.postRotate(theta * -1 + 180)。
                // 180 的相位差跟 SF Symbol 的朝上定义有关，**没真机对过**。
                .rotationEffect(.degrees(-slam.pose.theta))
        }
        .position(p)
    }

    private func waypointDot(_ wp: SlamService.Waypoint, fit: CGRect, image: UIImage) -> some View {
        let p = screenPoint(x: wp.x, y: wp.y, fit: fit, image: image)
        return ZStack {
            Circle()
                .fill(Color.green)
                .frame(width: 18, height: 18)
            Text("\(wp.index)")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
        }
        .position(p)
    }

    /// 左下角的 1 米标尺。地图是做等比缩放的，刻度线必须跟着缩放算，不能写死。
    private func scaleBar(fit: CGRect, image: UIImage) -> some View {
        let iw = max(Double(image.size.width), 1)
        let length = max(fit.width * CGFloat(slam.pose.scale / iw), 6)
        return HStack(spacing: 4) {
            Rectangle()
                .fill(Color.primary.opacity(0.5))
                .frame(width: length, height: 2)
            Text("1m")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(8)
        .position(x: fit.minX + length / 2 + 12, y: fit.maxY - 12)
    }

    // MARK: - 控件

    private var controls: some View {
        HStack(alignment: .center, spacing: 16) {
            directionPad
            scanButton
            VStack(spacing: 8) {
                Button {
                    slam.newRoom()
                } label: {
                    Label("新房间", systemImage: "square.split.2x1")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!slam.isReady)
            }
            .frame(maxWidth: 120)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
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

    /// 官方是 down / up 成对：按下开始走、松手立刻停。
    ///
    /// 原来四个方向共用一个 `isPressed`，按「左转」时「往上走」也会被当成已按下，
    /// 松手还会互相发 up。改成记「当前是哪个方向按着」，只允许一个。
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

    private var scanButton: some View {
        VStack(spacing: 4) {
            Button {
                slam.scan()
            } label: {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 24, weight: .semibold))
                    .frame(width: 66, height: 66)
                    .background(
                        Circle().fill(Color.accentColor.opacity(slam.isReady ? 0.16 : 0.06))
                    )
                    .foregroundStyle(slam.isReady ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(!slam.isReady)
            Text("扫描打点")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 日志

    private var logBar: some View {
        ScrollView {
            Text(slam.logText)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
        }
        .frame(height: 62)
    }
}
