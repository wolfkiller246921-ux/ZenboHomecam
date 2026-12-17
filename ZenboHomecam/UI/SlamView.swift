import SwiftUI
import WebRTC
import UIKit

/// 建图页 —— 按 `_homecam/设计/建图界面规格书-20261212.md` 复刻官方走动界面。
///
/// 所有尺寸/颜色/字号来自官方 APK 的 `resources.arsc` + 布局 XML（androguard 解出来的实测值），
/// 不是估的：Android `dp` 与 iOS `pt` 同量级，这里直接按 1dp = 1pt 摆。
///
/// **和官方的已知差异（有意为之，不是漏了）**
/// - 官方第 1 层是**机器人摄像头视频**铺满全屏；建图会话现在走的是纯数据通道（`.slam` 策略关了音视频），
///   所以这一层用地图大图代替，等视频接进来换成视频层即可。
/// - 官方 150/200/250/300cm 四个数字由代码按实时距离切显隐，**触发阈值没拆到**（见规格书 §9.4），
///   这里当静态透视刻度画，不声称是实时值。
/// - ~~「完成建图」按钮先置灰：保存/命名流程还没接入~~。
///   【2026-12-17】已接官方两步：命名（`Submap_Sync::`）→「所有地图 → 全部完成」（`Submap::`）→
///   等机器人回 `hangup_via_caller` → 弹「地图建立完成」。见 `saveSheet`。
/// - 精准/普通模式弹窗不做（已确认它只改本地"打点过密"提示阈值 1.5m→3.0m）。
///
/// ⚠️ 本页**不要**再套 `NavigationStack`：入口是 `MoreTab` 里的 `NavigationLink`，外层已有栈。
struct SlamView: View {
    @EnvironmentObject private var robot: RobotService
    @EnvironmentObject private var slam: SlamService
    @Environment(\.dismiss) private var dismiss

    @State private var confirmStop = false
    /// 【2026-12-14】方向盘改成单摇杆：一次只按一个方向，靠它记住当前方向。
    @State private var stickDir: String?
    /// 摇杆头相对圆心的位移（只影响显示，限幅在盘内）。
    @State private var stickKnob: CGSize = .zero
    /// 【2026-12-14】只留一个弹窗入口：两个 `.sheet(isPresented:)` 挂在同一个 view 上时，
    /// 实测只有一个会生效（另一个点了没反应）。改成枚举驱动单一 `.sheet(item:)`。
    @State private var sheet: SheetKind?

    enum SheetKind: String, Identifiable {
        case log, save
        var id: String { rawValue }
    }
    @State private var showCompass = false
    /// 保存流程（2026-12-17 改为官方两步）：命名（Submap_Sync）→ 所有地图（全部完成 → Submap::）→ 等 hangup_via_caller
    @State private var roomName = ""
    @State private var saveResult: String?
    /// 命名已同步（= 面板从「地图命名」翻到「所有地图」）
    @State private var named = false
    /// 「完成所有地图建立」确认弹窗
    @State private var showFinishConfirm = false
    /// 收到 hangup_via_caller 后弹「地图建立完成」
    @State private var showMapDoneAlert = false
    /// 地图已建立完成（面板切到收尾页：标注自检）
    @State private var mapFinished = false
    /// 保存后「标注做完了没」的自检结果（读机器人房间库）
    @State private var roomCheck: SlamService.RoomCheck?
    @State private var checkingRooms = false
    /// 罗盘指针当前角度（度，顺时针，0 = 正上）。确定后写进 `slam.compassAngle`。
    @State private var compassDrag: Double = 0
    /// 正在问机器人"有没有图"
    @State private var probing = false
    /// 探测到已有地图时，先弹这个再决定要不要清
    @State private var wipeInfo: SlamService.HasMapInfo?

    /// 官方尺寸（Android dp = iOS pt）。数值来自 `resources.arsc` 与布局 XML。
    private enum Metric {
        static let edge: CGFloat = 10
        static let edgeBottom: CGFloat = 11
        static let finishTop: CGFloat = 138
        static let finishLeading: CGFloat = 18
        static let wheel: CGFloat = 196
        static let wheelButton: CGFloat = 68
        static let scan: CGFloat = 115
        static let miniMapW: CGFloat = 175
        static let miniMapH: CGFloat = 129
        static let barW: CGFloat = 112
        static let barH: CGFloat = 18
    }

    private static let neon = Color(red: 0, green: 1, blue: 240.0 / 255.0)
    private static let warn = Color(red: 1, green: 6.0 / 255.0, blue: 6.0 / 255.0)

    var body: some View {
        stage
            .background(Color.black)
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
                    Button(slam.isReady ? "结束" : (probing ? "检查中…" : "开始")) {
                        if slam.isReady {
                            confirmStop = true
                        } else if !probing {
                            beginWithMapCheck()
                        }
                    }
                    .disabled(probing)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        compassDrag = slam.compassAngle
                        showCompass = true
                    } label: {
                        Image(systemName: "safari")
                    }
                    .disabled(!slam.isReady)
                    .accessibilityLabel("罗盘")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        sheet = .log
                    } label: {
                        Image(systemName: "text.alignleft")
                    }
                    .accessibilityLabel("日志")
                }
            }
            // 【2026-12-14】横屏时底部的「更多」标签栏很占位置且极易误触，建图页里隐藏它。
            .toolbar(.hidden, for: .tabBar)
            .alert("结束建图？", isPresented: $confirmStop) {
                Button("结束", role: .destructive) {
                    slam.stop()
                    dismiss()
                }
                Button("继续建图", role: .cancel) { }
            } message: {
                // 官方建图会话一 onCreate 就清 `/sdcard/.slammap`，中途退出＝旧图已删、新图未存。
                Text("结束后机器人会回到桌面。注意：建图一进入就会清空机器人上的旧地图，中途退出不会保留这次扫的内容。")
            }
            .onAppear {
                // 【2026-12-14】建图期间不许自动锁屏。
                // 实测 11:32:41 那次 `NWError 53 - Software caused connection abort`，
                // 现象与「iPhone 自动锁屏 → App 被挂起 → 系统收回 socket」完全吻合；
                // 一旦挂起，机器人侧 20 秒后 `startReConnectTimeOut`，会话直接收摊。
                UIApplication.shared.isIdleTimerDisabled = true
                // 官方建图是横屏的（走动界面按 16:9 横屏排版），这里跟着转。
                setOrientation(.landscape)
            }
            .onDisappear {
                UIApplication.shared.isIdleTimerDisabled = false
                // 【2026-12-14】不能恢复成 .portrait —— 那会把整个 App 锁成竖屏，
                // 看家页的横屏布局（转头摇杆只在横屏里）就出不来了。
                setOrientation(.allButUpsideDown)
                // 【2026-12-14】原来是 `if slam.isReady` 才收场：握手到一半退出就没人收，
                // 机器人那边会话挂着，下一次建图/看家都起不来，得手动去收。
                // 现在无条件 stop()，stop() 自己不依赖就绪状态。
                slam.stop()
            }
            .sheet(item: $sheet) { kind in
                switch kind {
                case .log: logSheet
                case .save: saveSheet
                }
            }
    }

    // MARK: - 画面

    private var stage: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                // ① 官方第一层：机器人摄像头画面铺满全屏。
                //    没接到视频轨时用地图大图顶上（否则整页只剩黑底）。
                Group {
                    if slam.videoTrack != nil {
                        SlamVideoView(track: slam.videoTrack)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                    } else {
                        mapField(geo.size)
                    }
                }

                // ② 渐变压暗（官方第 2 层，alpha 0.7；这里稍轻一点，免得地图全黑）
                Image("bg_gradient")
                    .resizable()
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .opacity(0.6)
                    .allowsHitTesting(false)

                // ③ 三米线网格（官方第 3 层）+ 透视刻度
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    ZStack(alignment: .bottom) {
                        Image("slam300line_green")
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .opacity(0.85)
                        gridLabels
                            .padding(.bottom, 6)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .allowsHitTesting(false)

                centerHint

                // 原地转圈阶段的进度框（官方居中，槽体 427pt，按屏宽等比缩）
                if let p = slam.scanProgress {
                    scanProgressLayer(p, width: geo.size.width)
                }
                // 阻断性错误（抱起 / 没拔电 / 存储不足 / 系统错误 / 网络断线）
                if let alert = slam.activeAlert {
                    alertLayer(alert)
                }
                // 开始建图前查到已有地图 → 必须先确认（官方一建图就清库，无回收站）
                if let info = wipeInfo {
                    wipeLayer(info)
                }
                // 罗盘转盘（人工标朝向，无传感器）
                if showCompass {
                    compassLayer
                }
            }
            // ④ 控件层，位置全部照官方
            // 横屏后手机高度只有 390~430pt，官方那套「左上完成 138 + 左下圆盘 196」会互相压住，
            // 所以这里两个尺寸都按屏幕高度算：圆盘按比例缩，完成按钮往下压到圆盘上方为止。
            .overlay(alignment: .bottomLeading) { wheel(side: wheelSide(geo.size.height)) }
            .overlay(alignment: .topTrailing) { topRightColumn.padding(.top, Metric.edgeBottom).padding(.trailing, Metric.edge) }
            .overlay(alignment: .topLeading) { finishButton.padding(.top, saveTop(geo.size.height)).padding(.leading, Metric.finishLeading) }
            .overlay(alignment: .topLeading) { lastPointBadge.padding(.top, Metric.edgeBottom).padding(.leading, Metric.edge) }
            .overlay(alignment: .bottomTrailing) {
                // 罗盘打开时这块要让位，否则它的点击区会压在罗盘的按钮上（12-14 卡住的直接原因）
                scanButton
                    .padding(.bottom, Metric.edgeBottom)
                    .padding(.trailing, Metric.edge)
                    .allowsHitTesting(!showCompass)
                    .opacity(showCompass ? 0.25 : 1)
            }
            .overlay(alignment: .top) { obstacleBar.padding(.top, Metric.edgeBottom) }
        }
    }

    // MARK: - 地图（官方视频位）

    private func mapField(_ size: CGSize) -> some View {
        let box = CGSize(width: size.width, height: size.height * 0.70)
        return VStack {
            Spacer(minLength: 0)
            mapCanvas(box)
                .frame(width: box.width, height: box.height)
            Spacer(minLength: 0)
        }
        .padding(.top, 24)
        .padding(.bottom, 90)
        .allowsHitTesting(false)
    }

    private func mapCanvas(_ box: CGSize) -> some View {
        ZStack {
            if let image = slam.mapImage {
                mapLayer(image, box: box)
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
                .opacity(0.9)

            ForEach(slam.waypoints) { wp in
                waypointDot(wp, fit: fit, image: image)
            }

            if slam.pose.valid {
                robotDot(fit: fit, image: image)
            }

            scaleBar(fit: fit, image: image)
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
                .fill(Self.neon.opacity(0.85))
                .frame(width: 16, height: 16)
            Text("\(wp.index)")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.black)
        }
        .position(p)
    }

    /// 左下角的 1 米标尺。地图做等比缩放，刻度线必须跟着算，不能写死。
    private func scaleBar(fit: CGRect, image: UIImage) -> some View {
        let iw = max(Double(image.size.width), 1)
        let length = max(fit.width * CGFloat(slam.pose.scale / iw), 6)
        return HStack(spacing: 4) {
            Rectangle()
                .fill(Self.neon.opacity(0.7))
                .frame(width: length, height: 2)
            Text("1m")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Self.neon)
        }
        .padding(8)
        .position(x: fit.minX + length / 2 + 12, y: fit.maxY - 12)
    }

    // MARK: - 三米线刻度（官方靠实时距离切显隐，阈值未拆到，这里当静态透视）

    private var gridLabels: some View {
        VStack(spacing: 2) {
            Text("300").font(.system(size: 10, weight: .medium))
            Text("250").font(.system(size: 13, weight: .medium))
            Text("200").font(.system(size: 16, weight: .medium))
            Text("150").font(.system(size: 22, weight: .medium))
        }
        .foregroundStyle(.white.opacity(0.55))
        .shadow(color: Self.neon.opacity(0.6), radius: 3)
        .frame(maxWidth: .infinity)
    }

    // MARK: - 方向盘（官方：左下 10/11，整体 −45°，底盘 196pt、单键 68pt）

    /// 横屏高度只有 390~430pt，196pt 的圆盘会把左上的「完成建图」压住。
    /// 按屏高取 42%，下限 132（再小就按不准了）。
    private func wheelSide(_ h: CGFloat) -> CGFloat {
        min(Metric.wheel, max(132, h * 0.42))
    }

    /// 完成按钮的顶距：官方 138，但要保证它的底边落在圆盘顶边之上（留 8pt 空隙）。
    /// 完成按钮整块约 100pt 高（图标 74 + 文字）。
    private func saveTop(_ h: CGFloat) -> CGFloat {
        let limit = h - wheelSide(h) - Metric.edgeBottom - 108
        return min(Metric.finishTop, max(0, limit))
    }

    /// 单摇杆：整块底盘都能拖，方向按“主轴”判定（上下 / 左右），不会出现斜着走的中间态。
    ///
    /// 【2026-12-14 第四次改】前面试过四键（官方那样），但：
    /// - `.offset` 摆位 → 命中区不跟着走，只有最上面那块能响应
    /// - `.position` 摆位 → 定位视图把容器撑大，四个键散落、和底盘对不上
    /// - 四键各自的图标还带 45° 旋转补偿，按“正上方”实际给的是斜向观感
    /// 现在按用户要求改成单杆：拖到哪算哪，主轴定方向，同一次拖动里换方向会先松再按。
    private func wheel(side: CGFloat) -> some View {
        let k = side / Metric.wheel
        let btn = Metric.wheelButton * k
        let limit = side * 0.26
        return ZStack {
            Image("fourwaybutton_bg")
                .resizable()
                .frame(width: side, height: side)
                .opacity(slam.isReady ? 0.95 : 0.45)

            // 四个箭头只是指示牌，不接收点击（手势挂在下层整块盘上）。
            // 【2026-12-14】素材里的箭头**本身画的是右上 45°**（官方靠外层容器整体 −45° 转正），
            // 所以这里每个都要再补一个 −45°：上 −45 / 右 +45 / 下 +135 / 左 −135。
            // 之前按“素材朝右”补偿，结果四个箭头全是斜的 —— 这也是“看着像斜着走”的来源。
            arrowIcon(-45, size: btn).frame(width: side, height: side, alignment: .top)
            arrowIcon(135, size: btn).frame(width: side, height: side, alignment: .bottom)
            arrowIcon(-135, size: btn).frame(width: side, height: side, alignment: .leading)
            arrowIcon(45, size: btn).frame(width: side, height: side, alignment: .trailing)

            // 摇杆头
            Circle()
                .fill(Color(red: 0, green: 0.76, blue: 0.88).opacity(0.92))
                .frame(width: side * 0.32, height: side * 0.32)
                .overlay(
                    Image(systemName: "circle.grid.cross")
                        .font(.system(size: side * 0.11, weight: .bold))
                        .foregroundStyle(.white.opacity(0.92))
                )
                .offset(stickKnob)
                .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
                .allowsHitTesting(false)
        }
        .frame(width: side, height: side)
        .contentShape(Circle())
        .gesture(stickGesture(limit: limit))
        .padding(.leading, Metric.edge)
        .padding(.bottom, Metric.edgeBottom)
    }

    private func arrowIcon(_ angle: Double, size: CGFloat) -> some View {
        Image("fourwaybutton_normal_top")
            .resizable()
            .frame(width: size, height: size)
            .rotationEffect(.degrees(angle))
            .opacity(slam.isReady ? 0.85 : 0.3)
            .allowsHitTesting(false)
    }

    private func stickGesture(limit: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let t = value.translation
                let d = sqrt(t.width * t.width + t.height * t.height)
                let clamped = min(d, limit)
                let a = atan2(t.height, t.width)
                stickKnob = CGSize(width: cos(a) * clamped, height: sin(a) * clamped)

                let dir = stickDirection(t, deadzone: limit * 0.32)
                guard dir != stickDir else { return }
                if let old = stickDir { slam.hold(old, down: false) }
                if let new = dir { slam.hold(new, down: true) }
                stickDir = dir
            }
            .onEnded { _ in
                if let old = stickDir { slam.hold(old, down: false) }
                stickDir = nil
                withAnimation(.easeOut(duration: 0.12)) { stickKnob = .zero }
            }
    }

    /// 主轴判定：横向位移更大就判左右，否则判前后。斜拖也只出一种命令。
    private func stickDirection(_ t: CGSize, deadzone: CGFloat) -> String? {
        let d = sqrt(t.width * t.width + t.height * t.height)
        guard d >= deadzone else { return nil }
        if abs(t.width) > abs(t.height) {
            return t.width > 0 ? "right" : "left"
        }
        return t.height > 0 ? "backward" : "forward"
    }

    // MARK: - 强制横屏

    /// 两步都要做：先改 AppDelegate 报告的可用方向，再让 windowScene 真正转过去。
    /// 再补一次延迟重试：页面刚压栈时偶尔第一次请求会被系统丢掉（尤其是从标签栏里推开的情况）。
    private func setOrientation(_ mask: UIInterfaceOrientationMask) {
        AppDelegate.orientationLock = mask
        requestGeometry(mask)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { requestGeometry(mask) }
    }

    private func requestGeometry(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }

    // MARK: - 右上：电量 + 地图缩略

    private var topRightColumn: some View {
        VStack(alignment: .trailing, spacing: 6) {
            batteryRow
            miniMap
        }
    }

    private var batteryRow: some View {
        HStack(spacing: 6) {
            Text("电量")
                .font(.system(size: 16, weight: .medium))
            Image(batteryAsset)
                .resizable()
                .frame(width: 28, height: 14)
            Text(slam.battery.map { "\($0)%" } ?? "--")
                .font(.system(size: 14, weight: .medium))
                .shadow(color: Self.warn, radius: 4)
        }
        .foregroundStyle(.white)
        .opacity(slam.battery == nil ? 0 : 1)
    }

    private var batteryAsset: String {
        switch slam.battery ?? 0 {
        case 76...: return "slam_battery_100precentage"
        case 51...: return "slam_battery_75precentage"
        case 26...: return "slam_battery_50precentage"
        default: return "slam_battery_25precentage"
        }
    }

    private var miniMap: some View {
        ZStack {
            Image("subscreen_outline")
                .resizable()
                .frame(width: Metric.miniMapW, height: Metric.miniMapH)
            if let image = slam.mapImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(6)
                    .frame(width: Metric.miniMapW, height: Metric.miniMapH)
            }
        }
        .frame(width: Metric.miniMapW, height: Metric.miniMapH)
        .opacity(slam.mapImage == nil ? 0 : 1)
    }

    // MARK: - 左上：完成建图

    private var finishButton: some View {
        // 【2026-12-17】官方两步：命名（Submap_Sync）→ 所有地图（全部完成 → Submap::）→ 等 hangup_via_caller
        Button {
            saveResult = nil
            named = false
            mapFinished = false
            if roomName.isEmpty { roomName = "房间1" }
            sheet = .save
        } label: {
            VStack(spacing: 2) {
                Image("btn_save")
                    .resizable()
                    .frame(width: 72, height: 74)
                Text("完成建图")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white)
                    .shadow(color: Self.neon.opacity(0.8), radius: 4)
            }
        }
        .buttonStyle(.plain)
        .disabled(!slam.isReady)
        .opacity(slam.isReady ? 1 : 0.35)
        .accessibilityHint("输入房间名 → 所有地图 → 全部完成；机器人回 hangup_via_caller 才算保存成功")
    }

    private func roomSummary(_ rc: SlamService.RoomCheck) -> String {
        if rc.count == 0 {
            return "机器人上还没有房间（标注库 0 个）。标注没做完，或者标注时没点「确认完成并储存标记」。"
        }
        let list = rc.names.prefix(8).joined(separator: "、")
        let more = rc.names.count > 8 ? " 等 \(rc.names.count) 个" : ""
        return "标注库 \(rc.count) 个：\(list)\(more)；规划库 \(rc.planCount) 个。"
    }

    private func runRoomCheck(sync: Bool) {
        checkingRooms = true
        let host = robot.host
        let port = robot.port
        let pwd = robot.password
        Task { @MainActor in
            let rc = sync
                ? await slam.syncRooms(host: host, port: port, password: pwd)
                : await slam.checkRooms(host: host, port: port, password: pwd)
            roomCheck = rc
            checkingRooms = false
        }
    }

    private var saveSheet: some View {
        NavigationStack {
            Form {
                if mapFinished {
                    // —— 收尾：机器人已回 hangup_via_caller ——
                    Section {
                        Text("地图建立完成").font(.headline)
                        Text("请使用 Zenbo 对地图进行标记与校正。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    // 【2026-12-14】标注做完后的自检。搬回家自己调试时，没人帮着看日志，
                    // 这两步就是判断「goTo("客厅") 到底能不能用」的唯一办法。
                    Section("在机器人屏幕上标完之后，回这里检查") {
                        if let rc = roomCheck {
                            Text(roomSummary(rc))
                                .font(.callout)
                            if rc.count > 0 && rc.planCount == 0 {
                                Text("标注库有、规划库还没有。点下面「同步到规划库」，否则 goTo(\"房间名\") 认不出来。")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text("房间名存在机器人的「标注库」，导航读的是「规划库」，中间要同步一次。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Button(checkingRooms ? "检查中…" : "检查机器人上的房间") {
                            runRoomCheck(sync: false)
                        }
                        .disabled(checkingRooms)
                        Button("同步标注 → 规划库") {
                            runRoomCheck(sync: true)
                        }
                        .disabled(checkingRooms || (roomCheck?.count ?? 0) == 0)
                    }
                } else if !named {
                    // —— 第 1 步：命名（官方「地图命名」弹窗；确认 → Submap_Sync）——
                    Section("给这次扫的地图起个名字") {
                        TextField("例如：客厅", text: $roomName)
                    }
                    Section {
                        Text("点「下一步」把名字同步给机器人（官方 Submap_Sync）；再在「所有地图」点「全部完成」，机器人收到 Submap:: 才会写库。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let result = saveResult {
                        Section { Text(result).font(.callout) }
                    }
                } else {
                    // —— 第 2 步：所有地图（官方「所有地图」页；全部完成 → Submap::）——
                    Section("所有地图") {
                        ForEach(Array(slam.submaps.enumerated()), id: \.element.id) { idx, sm in
                            HStack {
                                Text(String(format: "%02d", idx + 1)).monospacedDigit()
                                Text(sm.keyword.isEmpty ? roomName + "的地图" : sm.keyword)
                                Spacer()
                                if sm.sid >= 0 && sm.uid >= 0 {
                                    Text("sid \(sm.sid) · uid \(sm.uid)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        if slam.submaps.isEmpty {
                            Text("机器人还没报「子图已建立」（isSubmapCreated），先等它扫出第一块再保存。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let result = saveResult {
                        Section { Text(result).font(.callout) }
                    }
                    Section {
                        Text(slam.savePhase == .committing
                             ? "已发 Submap::，等机器人回 hangup_via_caller…"
                             : "点「全部完成」→ 确认 → 发 Submap:: 给机器人，它回 hangup_via_caller 才算保存成功。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(mapFinished ? "地图建立完成" : (named ? "所有地图" : "地图命名"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !named {
                        Button("取消") {
                            saveResult = nil
                            sheet = nil
                        }
                    } else if mapFinished {
                        Button("关闭") {
                            resetSaveState()
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if !named {
                        Button("下一步") {
                            let r = slam.syncSubmapNames(keyword: roomName)
                            saveResult = r
                            if slam.savePhase == .namesSynced { named = true }
                        }
                    } else if !mapFinished {
                        Button("全部完成") { showFinishConfirm = true }
                    }
                }
            }
            .alert("完成所有地图建立", isPresented: $showFinishConfirm) {
                Button("取消", role: .cancel) { }
                Button("确认") {
                    saveResult = slam.commitMap(keyword: roomName)
                }
            } message: {
                Text("是否已建立家中所有的地图，按下确定后将无法再修改")
            }
            .alert("地图建立完成", isPresented: $showMapDoneAlert) {
                Button("确认") {
                    mapFinished = true
                    slam.stop()
                }
            } message: {
                Text("请使用 Zenbo 对地图进行标记与校正")
            }
            .onChange(of: slam.savePhase) { _, phase in
                if phase == .done { showMapDoneAlert = true }
            }
        }
    }

    /// 保存面板收尾复位（取消/关闭都要清，否则下次打开还停在上次状态）
    private func resetSaveState() {
        named = false
        mapFinished = false
        saveResult = nil
        showFinishConfirm = false
        showMapDoneAlert = false
        sheet = nil
    }

    // MARK: - 左上：距上一个点

    private var lastPointBadge: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("距上一个点")
                .font(.system(size: 18))
                .foregroundStyle(.white)
            Text(distanceText)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.black.opacity(0.55))
                )
        }
        .opacity(slam.distanceFromLastWaypoint == nil ? 0 : 1)
    }

    private var distanceText: String {
        guard let d = slam.distanceFromLastWaypoint else { return "--" }
        return String(format: "%.0f cm", d * 100)
    }

    // MARK: - 右下：扫描打点（官方 115pt，文字 22pt）

    private var scanButton: some View {
        VStack(spacing: 2) {
            ZStack {
                Image("btn_scan_bg")
                    .resizable()
                    .frame(width: Metric.scan, height: Metric.scan)
                Image("btn_scan_light")
                    .resizable()
                    .frame(width: Metric.scan, height: Metric.scan)
                    .opacity(slam.isReady ? 0.55 : 0)
            }
            Text("扫描")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white)
                .shadow(color: Self.neon.opacity(0.8), radius: 4)
        }
        .opacity(slam.isReady ? 1 : 0.35)
        .contentShape(Rectangle())
        .onTapGesture { slam.scan() }
    }

    // MARK: - 顶部：障碍条（机器人只在按方向键期间推距离）

    private var obstacleBar: some View {
        VStack(spacing: 2) {
            Text("距离障碍物")
                .font(.system(size: 16))
                .foregroundStyle(.white)

            HStack(alignment: .center, spacing: 8) {
                Image("zenbo")
                    .resizable()
                    .frame(width: 12, height: 19)

                ZStack(alignment: .leading) {
                    Image("safebar_outline")
                        .resizable()
                        .frame(width: Metric.barW, height: Metric.barH)
                    Image(barDanger ? "safebar_strip_red" : "slam_safebar_strip")
                        .resizable()
                        .frame(width: barFill, height: Metric.barH - 2)
                        .offset(x: 1)
                    Image(barDanger ? "safebar_head_red" : "safebar_head")
                        .resizable()
                        .frame(width: 17, height: 31)
                        .offset(x: max(barFill - 8, 0))
                }
                .frame(width: Metric.barW, height: 31)

                Image("safebar_cones")
                    .resizable()
                    .frame(width: 28, height: 30)
            }

            HStack(spacing: 0) {
                Text("35").font(.system(size: 14))
                Spacer().frame(width: 34)
                Text("60").font(.system(size: 14))
                Spacer().frame(width: 4)
                Text("cm").font(.system(size: 14))
            }
            .foregroundStyle(.white.opacity(0.7))
            .frame(width: Metric.barW, alignment: .trailing)
        }
        .opacity(slam.obstacleDistance == nil ? 0 : 1)
    }

    /// 官方阈值：≤0.35 危险 / 0.35~0.6 靠近 / >0.6 安全。素材只有绿与红两套，
    /// 中间段沿用红色（官方也是靠换图，不是染色）。
    private var barDanger: Bool {
        (slam.obstacleDistance ?? 9) <= 0.6
    }

    /// 0.6 米算满格。
    private var barFill: CGFloat {
        let d = slam.obstacleDistance ?? 0
        let ratio = min(max(d / 0.6, 0.06), 1.0)
        return CGFloat(ratio) * Metric.barW
    }

    // MARK: - 中央提示

    private var centerHint: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.dashed")
                .font(.system(size: 38))
                .foregroundStyle(Self.neon.opacity(0.35))
            Text(slam.stage.text)
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
            if slam.isReady && slam.mapImage == nil {
                Text("通道已开。地图要等机器人发 sync_data_size 之后才会推过来。")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.5))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }
        }
        .opacity(slam.isReady && slam.mapImage != nil ? 0 : 1)
    }

    // MARK: - 扫描进度（官方槽体 427pt，按屏宽等比缩）

    private func scanProgressLayer(_ p: Double, width: CGFloat) -> some View {
        let k = min(1, (width - 48) / 427)
        let fill = CGFloat(min(max(354 * p, 2), 354))
        let headX = CGFloat(29 + 340 * p)
        return VStack(spacing: 6) {
            HStack(spacing: 14) {
                Text("扫描进度")
                    .font(.system(size: 19))
                Text("\(Int((p * 100).rounded()))%")
                    .font(.system(size: 26, weight: .medium))
                    .shadow(color: Self.warn, radius: 4)
            }
            .foregroundStyle(.white)

            ZStack(alignment: .leading) {
                Image("slam_scanningbox")
                    .resizable()
                    .frame(width: 427, height: 37)
                Image("slam_scanningbox_line")
                    .resizable()
                    .frame(width: 354, height: 31)
                    .offset(x: 36)
                Image("slam_scanning_stripe")
                    .resizable(resizingMode: .tile)
                    .frame(width: fill, height: 11)
                    .offset(x: 36)
                Image("slam_scanning_head")
                    .resizable()
                    .frame(width: 15, height: 31)
                    .offset(x: headX)
            }
            .frame(width: 427, height: 37)
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 22)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.black.opacity(0.55))
        )
        .scaleEffect(k)
        .allowsHitTesting(false)
    }

    // MARK: - 阻断性错误

    private func alertLayer(_ alert: SlamService.SlamAlert) -> some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()

            VStack(spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Color.orange)
                    Text(alert.title)
                        .font(.system(size: 19, weight: .medium))
                }
                Text(alert.message)
                    .font(.system(size: 15))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.85))

                Button {
                    slam.dismissAlert()
                } label: {
                    Text("知道了")
                        .font(.system(size: 17, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Self.neon, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(.white)
            .padding(22)
            .frame(maxWidth: 320)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.black.opacity(0.92))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Self.neon.opacity(0.5), lineWidth: 1)
            )
        }
    }

    // MARK: - 开始前的地图检查（官方一建图就清库，没有回收站）

    /// 先问机器人"有没有图"：有就弹确认，没有就直接开。
    /// 判定在机器人侧做（`/slamhasmap` 以两个房间库为准，目录里的历史残留不算有图）。
    private func beginWithMapCheck() {
        probing = true
        Task {
            let info = await slam.probeHasMap(host: robot.host, port: robot.port, password: robot.password)
            probing = false
            if let info, info.hasMap {
                wipeInfo = info
            } else {
                slam.start(host: robot.host, port: robot.port, password: robot.password)
            }
        }
    }

    private func wipeLayer(_ info: SlamService.HasMapInfo) -> some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()

            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Color.orange)
                    Text("机器人上已有地图")
                        .font(.system(size: 19, weight: .medium))
                }

                Text(info.note.isEmpty ? "开始建图会清空机器人上的地图，且无法恢复。" : info.note)
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)

                Text("房间：标注库 \(info.labelCount) · 规划库 \(info.planningCount)")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))

                HStack(spacing: 12) {
                    Button("取消") { wipeInfo = nil }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.white.opacity(0.4), lineWidth: 1)
                        )

                    Button("清空并重建") {
                        wipeInfo = nil
                        slam.start(host: robot.host, port: robot.port, password: robot.password)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Self.warn)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Self.warn.opacity(0.8), lineWidth: 1)
                    )
                }
                .font(.system(size: 16, weight: .medium))
            }
            .foregroundStyle(.white)
            .padding(22)
            .frame(maxWidth: 330)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.black.opacity(0.93))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Color.orange.opacity(0.6), lineWidth: 1)
            )
        }
    }

    // MARK: - 罗盘转盘（人工标朝向，不是传感器）

    private var compassLayer: some View {
        ZStack {
            Color.black.opacity(0.7).ignoresSafeArea()

            ZStack {
                Image("slam_compass")
                    .resizable()
                    .frame(width: 81, height: 81)
                Image("slam_compass_pointer")
                    .resizable()
                    .frame(width: 151, height: 151)
                    .rotationEffect(.degrees(compassDrag))
                Image("slam_compass_scale")
                    .resizable()
                    .frame(width: 164, height: 164)
                Text("N")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color(red: 6.0 / 255, green: 201.0 / 255, blue: 213.0 / 255))
                    .offset(y: -108)
            }
            .frame(width: 250, height: 250)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        // 圆心＝这块 250×250 的中心
                        let dx = Double(v.location.x - 125)
                        let dy = Double(v.location.y - 125)
                        let deg = atan2(dx, -dy) * 180 / .pi
                        compassDrag = deg
                        // 官方存的是 0…360 的度，上报时再换算成弧度
                        slam.compassAngle = (deg + 360).truncatingRemainder(dividingBy: 360)
                    }
            )

            VStack {
                Spacer()
                // 【2026-12-14】原来放在右下角，被「扫描」圆钮整个盖住 → 点了没反应、退不出来。
                // 现在挪到屏幕正下方居中，加胶囊底，怎么点都不会被压住。
                HStack(spacing: 18) {
                    Button {
                        compassDrag = 0
                        slam.compassAngle = 0
                        showCompass = false
                    } label: {
                        Text("取消")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 26)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                    }
                    Button {
                        showCompass = false
                    } label: {
                        Text("确定")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Color(red: 4 / 255, green: 20 / 255, blue: 27 / 255))
                            .padding(.horizontal, 30)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(Self.neon))
                    }
                }
                .padding(.bottom, 26)
            }
        }
    }

    // MARK: - 日志

    private var logSheet: some View {
        NavigationStack {
            ScrollView {
                Text(slam.logText.isEmpty ? "暂无日志" : slam.logText)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .navigationTitle("通道日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { sheet = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// 机器人摄像头画面。
///
/// `RTCMTLVideoView` 是 WebRTC 自带的 Metal 渲染视图，本身实现 `RTCVideoRenderer`，
/// 所以 `track.add(view)` 就能出画。这里管两件事：别重复 add、拆掉时 remove。
struct SlamVideoView: UIViewRepresentable {
    let track: RTCVideoTrack?

    final class Coordinator {
        var attached: RTCVideoTrack?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView()
        view.videoContentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: RTCMTLVideoView, context: Context) {
        if context.coordinator.attached !== track {
            context.coordinator.attached?.remove(uiView)
            track?.add(uiView)
            context.coordinator.attached = track
        }
    }

    static func dismantleUIView(_ uiView: RTCMTLVideoView, coordinator: Coordinator) {
        coordinator.attached?.remove(uiView)
        coordinator.attached = nil
    }
}
