import SwiftUI

/// 设置首页（UI v2）。
///
/// 硬约束：**首屏不出现任何 TextField / Toggle / Slider**。
/// 以前 7 个 Section、30 多个控件平铺，找东西靠滚，而且"音量"旁边就是"媒体策略"和"改密码"。
/// 现在只留一张状态卡 + 四行入口，具体配置进二级页。
struct SettingsTab: View {
    @EnvironmentObject private var robot: RobotService
    @EnvironmentObject private var homecam: HomecamModel

    var body: some View {
        NavigationStack {
            List {
                statusCard

                Section("连接") {
                    NavigationLink {
                        RobotServiceSettingsView()
                    } label: {
                        SettingsRow(
                            icon: "wifi.router",
                            tint: ZTheme.brand,
                            title: "机器人服务",
                            subtitle: "\(robot.host):\(String(robot.port)) · \(robot.connected ? "已连接" : "未连接")"
                        )
                    }
                    NavigationLink {
                        FakeCloudSettingsView()
                    } label: {
                        SettingsRow(
                            icon: "cloud",
                            tint: Color(red: 0.30, green: 0.56, blue: 0.90),
                            title: "假云端",
                            subtitle: "\(homecam.settings.host):\(String(homecam.settings.port)) · \(homecam.settings.robotUID)"
                        )
                    }
                }

                Section("通话与播放") {
                    NavigationLink {
                        CallSettingsView()
                    } label: {
                        SettingsRow(
                            icon: "video",
                            tint: Color(red: 0.20, green: 0.52, blue: 0.96),
                            title: "看家与视频电话",
                            subtitle: MediaStrategy.all[min(homecam.settings.strategy, MediaStrategy.all.count - 1)].title
                        )
                    }
                    NavigationLink {
                        MediaSettingsView()
                    } label: {
                        SettingsRow(
                            icon: "music.note",
                            tint: Color(red: 0.85, green: 0.32, blue: 0.45),
                            title: "音乐与视频",
                            subtitle: robot.nasBase
                        )
                    }
                }

                Section {
                    NavigationLink {
                        AboutSettingsView()
                    } label: {
                        SettingsRow(
                            icon: "info.circle",
                            tint: Color(white: 0.45),
                            title: "关于与日志",
                            subtitle: Self.versionText
                        )
                    }
                }
            }
            .navigationTitle("设置")
            .task { await robot.refreshRobot() }
        }
    }

    /// 首屏唯一一张卡：机器人叫什么、连没连上、电量够不够让它走。
    private var statusCard: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("Zenbo").font(.title3.weight(.semibold))
                    Circle()
                        .fill(robot.connected ? Color.green : Color.secondary)
                        .frame(width: 8, height: 8)
                    Text(robot.connected ? "已连接" : "未连接")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                HStack(spacing: 0) {
                    metric("电量", "\(robot.battery)%", warn: robot.battery < 25)
                    Divider().frame(height: 26)
                    metric("剩余空间", robot.diskFree.isEmpty ? "—" : robot.diskFree, warn: false)
                    Divider().frame(height: 26)
                    // 【2026-12-11】以前把「负载 3.24（1 分钟）/ 4.22（5 分钟）· 4 核 · 可用内存…」
                    // 整句塞进 1/3 屏宽的格子，lineLimit(1) 直接裁掉半句。
                    // 现在只放一个百分比，细节移到「机器人服务」二级页。
                    metric("CPU 负载",
                           robot.robotLoad.isEmpty ? "—" : robot.robotLoad,
                           warn: robot.robotCpuPercent >= 80)
                }
                HStack(spacing: 10) {
                    Button {
                        Task { await robot.refreshRobot() }
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        Task { await robot.goCharge() }
                    } label: {
                        Label("回充电座", systemImage: "bolt.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .font(.callout)
            }
            .padding(.vertical, 2)
        }
    }

    private func metric(_ title: String, _ value: String, warn: Bool) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(warn ? .orange : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    /// Marketing version plus build number, so a screenshot is enough to tell
    /// which IPA is actually installed.
    static var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short)（\(build)）"
    }
}
