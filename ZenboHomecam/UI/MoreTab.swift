import SwiftUI

/// 第五个页签：放不参与通话、也不属于播放器的三件事 —— 相册、技能、家长监护。
///
/// 刻意做成"入口页 + 二级页"而不是继续往设置里塞：
/// 设置页已经三十多个控件，再加三个入口只会更难找。
struct MoreTab: View {
    @EnvironmentObject private var robot: RobotService
    @EnvironmentObject private var homecam: HomecamModel
    @EnvironmentObject private var more: MoreService

    @State private var showMap = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        AlbumView()
                    } label: {
                        entry(
                            "photo.on.rectangle.angled",
                            .pink,
                            "相册",
                            "机器人拍的照片和录像，可以存到手机"
                        )
                    }
                    NavigationLink {
                        SkillsView()
                    } label: {
                        entry(
                            "sparkles",
                            .purple,
                            "技能",
                            "讲故事、跟着我、闹钟、音量亮度…"
                        )
                    }
                    NavigationLink {
                        ParentalView()
                    } label: {
                        entry(
                            "figure.and.child.holdinghands",
                            .orange,
                            "家长监护",
                            "限制使用时长，到点自动锁定"
                        )
                    }
                    // 【2026-12-10】地图原来只在"通话/看家全屏页"的顶栏里，
                    // 不进那个界面根本找不到。这里给一个固定入口。
                    Button {
                        showMap = true
                    } label: {
                        entry(
                            "map",
                            .teal,
                            "地图 / 建图",
                            "看地图、关键帧进度、与上一点的距离"
                        )
                    }
                    // 【2026-12-11 21:30】官方建图（走机器人 9256，不走假云端）。
                    NavigationLink {
                        SlamView()
                    } label: {
                        entry(
                            "square.dashed.inset.filled",
                            .indigo,
                            "开始建图",
                            "遥控机器人扫房间，地图由机器人实时推过来"
                        )
                    }
                } footer: {
                    Text("相册和家长监护走假云端，技能和地图走机器人的 8765 服务。这些都不影响看家。")
                }
            }
            .navigationTitle("更多")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showMap) {
                MapSheet()
            }
            .task {
                await more.attach(host: robot.host, port: robot.port, password: robot.password)
            }
        }
    }

    private func entry(_ icon: String, _ tint: Color, _ title: String, _ subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}
