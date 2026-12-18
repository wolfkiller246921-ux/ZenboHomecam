import SwiftUI

/// 【0.6.34】互动页：除语音指令外的按键调用入口。【0.6.36】灯效收敛为固件支持项、去掉循环动作、加停止动作。
///
/// 灯效 / 表情 / 动作 / 状态 / 家庭日报，全部走机器人 8765 的 HTTP 接口，
/// 和语音调起的是同一套后端（Lights / Presence / Brain / Daily）。
/// 需要机器人 APK ≥ 4.9.338（`/action`、`/robotstatus` 与全量灯效参数）。
struct PlaygroundView: View {
    @EnvironmentObject private var more: MoreService
    @EnvironmentObject private var robot: RobotService

    @State private var side = "both"
    @State private var busyKey = ""
    /// 【0.6.37】当前选中的颜色：点颜色会记住，点呼吸/闪烁/跑马时带上它
    ///（之前效果按钮没传 color，后端按默认冰蓝渲染，所以选好颜色点跑马还是蓝的）
    @State private var selectedColorHex = "00B4FF"

    private struct EffectItem: Identifiable {
        let fx: String
        let name: String
        var id: String { fx }
    }

    private struct FaceItem: Identifiable {
        let face: String
        let name: String
        var id: String { face }
    }

    private struct ActionItem: Identifiable {
        let name: String
        let title: String
        var id: String { name }
    }

    private struct ColorItem: Identifiable {
        let name: String
        let hex: String
        let color: Color
        var id: String { hex }
    }

    // 【0.6.36】只列固件真正支持的 5 种（2017 固件的 LedsService 只认旧 pattern 17/18/19，
    // 新版 SDK 的 AURA 彩虹/星空等全部回 WHEEL_LIGHT_EINVAL，点了只会闪一下）。
    private let effects: [EffectItem] = [
        .init(fx: "static", name: "常亮"),
        .init(fx: "breath", name: "呼吸"),
        .init(fx: "blink", name: "闪烁"),
        .init(fx: "marquee", name: "跑马"),
        .init(fx: "off", name: "关灯"),
    ]

    private let colors: [ColorItem] = [
        .init(name: "冰蓝", hex: "00B4FF", color: Color(red: 0.0, green: 0.706, blue: 1.0)),
        .init(name: "红", hex: "FF3B30", color: .red),
        .init(name: "橙", hex: "FF9500", color: .orange),
        .init(name: "黄", hex: "FFCC00", color: .yellow),
        .init(name: "绿", hex: "34C759", color: .green),
        .init(name: "青", hex: "00E5C3", color: .teal),
        .init(name: "紫", hex: "AF52DE", color: .purple),
        .init(name: "粉", hex: "FF2D92", color: .pink),
        .init(name: "白", hex: "FFFFFF", color: .white),
    ]

    private let faces: [FaceItem] = [
        .init(face: "HAPPY", name: "开心"),
        .init(face: "SHY", name: "害羞"),
        .init(face: "PLEASED", name: "满意"),
        .init(face: "PROUD", name: "自豪"),
        .init(face: "CONFIDENT", name: "自信"),
        .init(face: "INTERESTED", name: "好奇"),
        .init(face: "EXPECTING", name: "期待"),
        .init(face: "QUESTIONING", name: "疑问"),
        .init(face: "DOUBTING", name: "疑惑"),
        .init(face: "SHOCKED", name: "惊讶"),
        .init(face: "WORRIED", name: "担心"),
        .init(face: "HELPLESS", name: "无奈"),
        .init(face: "LAZY", name: "懒洋洋"),
        .init(face: "DEFAULT", name: "默认"),
    ]

    // 【0.6.36】去掉「晃头」：那是官方循环动作 Head_twist_1_loop(26)，停不下来。
    // 只留会自己结束的头部动作；另配一个「停止动作」按钮兜底。
    private let actions: [ActionItem] = [
        .init(name: "nod", title: "点头"),
        .init(name: "shake_head", title: "摇头"),
        .init(name: "head_up_1", title: "抬头"),
        .init(name: "head_down_1", title: "低头"),
    ]

    private let columns = [GridItem(.adaptive(minimum: 76), spacing: 8)]

    var body: some View {
        List {
            statusSection
            visionSection
            lightsSection
            facesSection
            actionsSection
            dailySection
        }
        .navigationTitle("互动")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await more.attach(host: robot.host, port: robot.port, password: robot.password)
        }
    }

    // MARK: 状态

    private var statusSection: some View {
        Section {
            Button {
                Task { await more.refreshRobotStatus() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "gauge.with.dots.needle.50percent")
                    Text("刷新机器人状态")
                    Spacer()
                    if more.statusLoading { ProgressView() }
                }
            }
            if !more.statusText.isEmpty {
                Text(more.statusText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !more.playgroundMessage.isEmpty {
                Text("上一次：\(more.playgroundMessage)")
                    .font(.footnote)
                    .foregroundStyle(ZTheme.brand)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("状态")
        } footer: {
            Text("电量、充电、是否可移动与底盘诊断；和语音里问「你还有多少电」同一来源。")
        }
    }

    // MARK: 视觉

    private var visionSection: some View {
        Section {
            HStack(spacing: 8) {
                visionButton(op: "height", title: "量身高", icon: "ruler")
                visionButton(op: "face", title: "看表情", icon: "face.smiling")
                visionButton(op: "gesture", title: "看手势", icon: "hand.point.up.left")
            }
            .padding(.vertical, 2)
        } header: {
            Text("视觉（需要人站在机器人镜头前）")
        } footer: {
            Text("量身高/看表情/看手势走官方视觉服务，每次要等几秒；结果会显示在最上方的「上一次」里。")
        }
    }

    private func visionButton(op: String, title: String, icon: String) -> some View {
        Button {
            run(key: "vision-\(op)") {
                await more.playgroundVision(op)
            }
        } label: {
            VStack(spacing: 4) {
                if busyKey == "vision-\(op)" {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: icon).font(.body)
                }
                Text(title).font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(Color.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .foregroundStyle(.teal)
        }
        .buttonStyle(.plain)
        .disabled(busyKey == "vision-\(op)")
    }

    // MARK: 灯光

    private var lightsSection: some View {
        Section {
            Picker("亮哪边", selection: $side) {
                Text("双灯").tag("both")
                Text("左灯").tag("left")
                Text("右灯").tag("right")
            }
            .pickerStyle(.segmented)

            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(effects) { item in
                    Button {
                        run(key: "light-\(item.fx)") {
                            await more.playgroundLight(fx: item.fx, side: side,
                                                       color: item.fx == "off" ? nil : selectedColorHex)
                        }
                    } label: {
                        Text(item.name)
                            .font(.callout.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                item.fx == "off" ? Color.red.opacity(0.12) : ZTheme.brand.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                            .foregroundStyle(item.fx == "off" ? Color.red : ZTheme.brand)
                    }
                    .buttonStyle(.plain)
                    .disabled(busyKey == "light-\(item.fx)")
                }
            }
            .padding(.vertical, 2)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(colors) { c in
                        Button {
                            selectedColorHex = c.hex
                            run(key: "color-\(c.hex)") {
                                await more.playgroundLight(fx: "static", side: side, color: c.hex)
                            }
                        } label: {
                            Circle()
                                .fill(c.color)
                                .frame(width: 30, height: 30)
                                .overlay(
                                    Circle().stroke(
                                        selectedColorHex == c.hex ? ZTheme.brand : Color.primary.opacity(0.18),
                                        lineWidth: selectedColorHex == c.hex ? 3 : 1
                                    )
                                )
                                .overlay {
                                    if busyKey == "color-\(c.hex)" { ProgressView().controlSize(.mini) }
                                }
                                .accessibilityLabel(c.name)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("底座灯光")
        } footer: {
            Text("点颜色=常亮显示该颜色并记住它；再点呼吸/闪烁/跑马会用这个颜色播放。这台机器人的灯固件只支持常亮/呼吸/闪烁/跑马/关灯（彩虹/星空等是新一代固件的，这台不认）。")
        }
    }

    // MARK: 表情

    private var facesSection: some View {
        Section {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(faces) { item in
                    Button {
                        run(key: "face-\(item.face)") {
                            await more.playgroundFace(item.face)
                        }
                    } label: {
                        Text(item.name)
                            .font(.callout.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                    .disabled(busyKey == "face-\(item.face)")
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text("表情")
        } footer: {
            Text("点一下立即换脸。小智说话时会按情绪自动换表情；手动点的脸会在下一轮对话重新由小智接管。")
        }
    }

    // MARK: 动作

    private var actionsSection: some View {
        Section {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(actions) { item in
                    Button {
                        run(key: "action-\(item.name)") {
                            await more.playgroundAction(item.name)
                        }
                    } label: {
                        Text(item.title)
                            .font(.callout.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .foregroundStyle(.green)
                    }
                    .buttonStyle(.plain)
                    .disabled(busyKey == "action-\(item.name)")
                }
            }
            .padding(.vertical, 2)

            Button {
                run(key: "action-stop") {
                    await more.playgroundAction("stop")
                }
            } label: {
                HStack(spacing: 8) {
                    if busyKey == "action-stop" {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "stop.circle.fill")
                    }
                    Text("停止动作").font(.callout.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .disabled(busyKey == "action-stop")
        } header: {
            Text("动作（只放头部类）")
        } footer: {
            Text("点头/摇头/抬头/低头，不会让机器人走动，都会自己结束。已去掉「晃头」（循环动作停不下来）和看不出区别的「摇头2」。万一动作停不住，点红色「停止动作」。")
        }
    }

    // MARK: 日报

    private var dailySection: some View {
        Section {
            Button {
                Task { await more.refreshDaily() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text")
                    Text("生成今天的家庭日报")
                    Spacer()
                    if more.dailyLoading { ProgressView() }
                }
            }
            if !more.dailyText.isEmpty {
                ScrollView {
                    Text(more.dailyText)
                        .font(.footnote)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 320)
            }
        } header: {
            Text("家庭对话日报")
        } footer: {
            Text("第一期不区分说话人：谁说的都汇总在一起（按成员区分要等声纹接入）。只读机器人本地日志。")
        }
    }

    private func run(key: String, _ body: @escaping () async -> String) {
        busyKey = key
        Task {
            _ = await body()
            busyKey = ""
        }
    }
}
