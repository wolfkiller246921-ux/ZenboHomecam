import SwiftUI

/// 首页（UI v2）。
///
/// 改版要点（对应未修清单 P0-1/P0-2/P1-4/P1-5/P1-6/P1-7/P2-12）：
/// - 首屏**不再**塞端点 URL / CUSID / signalNote / callIssue，全部收进「详情」页；
/// - 机器人 ID 的输入框从首屏移走（点一下弹键盘挡住入口，改错一个字就连不上）；
/// - 两个入口不再"等宽 + 两种颜色"，改成**实心大卡 + 描边小卡**，主次靠形态；
/// - 常驻日志删掉，首屏不再满是英文；
/// - 电量放在状态行，因为"能不能让它走"取决于它。
struct HomeView: View {
    @EnvironmentObject private var model: HomecamModel
    @EnvironmentObject private var robot: RobotService
    @EnvironmentObject private var more: MoreService
    @Environment(\.scenePhase) private var scenePhase

    @State private var showDetail = false
    @State private var settleNote = ""

    var body: some View {
        NavigationStack {
            ZStack {
                if model.stage.showsCallScreen {
                    if model.settings.callStyle == .videoCall {
                        VideoCallScreen()
                    } else {
                        CallScreen()
                    }
                } else if model.stage.isWaiting {
                    DialingScreen()
                } else {
                    idleContent
                }
            }
            .toolbar(model.inCallFlow ? .hidden : .hidden, for: .navigationBar)
            .toolbar(model.inCallFlow ? .hidden : .visible, for: .tabBar)
            .onChange(of: model.settings) { _, _ in
                model.persistSettings()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    model.noteForeground()
                    // 回前台顺手探一次机器人服务；会话被清（它重启过）时能就地修好。
                    Task { await robot.probeAndRepair() }
                } else {
                    model.noteBackground()
                }
            }
        }
        .sheet(isPresented: $showDetail) {
            ConnectionDetailView()
        }
        // 【2026-12-11 18:05】首页「收场」要走 8765，而 MoreService 的 api 是在「更多」页
        // .task 里才挂上的 —— 用户如果没进过更多页，收场会回"还没连上机器人"。
        // 这里在首页也挂一次（重复挂是幂等的）。
        .task {
            await more.attach(host: robot.host, port: robot.port, password: robot.password)
        }
    }

    private var idleContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let failure = model.failureMessage {
                errorBanner(failure)
                    .padding(.top, 14)
            }
            Spacer(minLength: 12)
            homeCameraCard
                .padding(.top, 18)
            videoCallCard
                .padding(.top, 12)
            settleButton
                .padding(.top, 12)
            Spacer(minLength: 10)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    // MARK: 头部

    private var header: some View {
        Button {
            showDetail = true
        } label: {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.robotNickname)
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(.primary)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 7, height: 7)
                        Text(statusLine)
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                HStack(spacing: 2) {
                    Text("详情").font(.system(size: 13))
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.secondary)
            }
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
    }

    /// 状态行：房间 · 电量 · 充电中。电量来自 8765，没连上就只显示状态。
    private var statusLine: String {
        var parts: [String] = []
        switch model.phase {
        case .idle: parts.append("未连接")
        case .contacting: parts.append("正在连接…")
        case .authenticated: parts.append(model.currentRoom ?? "已连接")
        case .calling: parts.append("呼叫中")
        case .robotReady: parts.append("机器人已就绪")
        case .answered: parts.append("通话中")
        case .failed: parts.append("连接失败")
        }
        if robot.connected {
            parts.append("\(robot.battery)%")
            if robot.charging { parts.append("充电中") }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: 入口

    private var homeCameraCard: some View {
        Button {
            model.startCall(style: .homeCamera)
        } label: {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "house.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 4) {
                    Text("看家")
                        .font(.system(size: 22, weight: .bold))
                    Text("看画面 · 转头 · 让它走过去")
                        .font(.system(size: 13))
                        .opacity(0.85)
                }
                .foregroundStyle(.white)
                Spacer(minLength: 0)
                HStack(spacing: 3) {
                    Text("开始").font(.system(size: 13, weight: .semibold))
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.top, 4)
            }
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: 136, alignment: .topLeading)
            .background(ZTheme.brand, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: ZTheme.cardShadow, radius: 30, x: 0, y: 14)
        }
        .buttonStyle(.plain)
        .disabled(!model.canCall)
        .opacity(model.canCall ? 1 : 0.5)
    }

    private var videoCallCard: some View {
        Button {
            model.startCall(style: .videoCall)
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "video.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(ZTheme.brand)
                VStack(alignment: .leading, spacing: 3) {
                    Text("视频电话")
                        .font(.system(size: 17.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("双向画面 · 机器人要接听")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ZTheme.brand.opacity(0.6))
            }
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: 92)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(ZTheme.brandSoft, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
        .disabled(!model.canCall)
        .opacity(model.canCall ? 1 : 0.5)
    }

    // MARK: 收场

    /// 把还在进行的事情一次收干净：停音乐 + 回官方大眼睛。
    /// 不做二次确认 —— 它不改设置、不关机，误触的后果只是回桌面。
    private var settleButton: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                Task {
                    settleNote = "正在收场…"
                    settleNote = await more.settle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "house")
                    Text("收场")
                    Spacer(minLength: 0)
                    Text("停音乐 · 回表情")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 11)
                .padding(.horizontal, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.secondary.opacity(0.3), lineWidth: 1)
            )

            if !settleNote.isEmpty {
                Text(settleNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func errorBanner(_ text: String) -> some View {
        Button {
            showDetail = true
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(text)
                    .font(.system(size: 13))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Text("查看").font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(ZTheme.warnFg)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ZTheme.warnBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var statusColor: Color {
        switch model.phase {
        case .idle: return .secondary
        case .contacting, .calling: return .orange
        case .authenticated, .robotReady, .answered: return .green
        case .failed: return .red
        }
    }
}
