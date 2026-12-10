import SwiftUI

/// 家长监护：让机器人在指定时长后拒绝继续玩。
///
/// **这一页发的是消息，不是直接改机器人的设置。**
/// 机器人侧的真源是 `content://com.asus.robot.contentprovider/parent_control`，
/// 它的读写权限是 `signature|privileged`，我们的 APK 申请不到；
/// 而官方手机端本来就是发一条推送让机器人自己执行。我们照抄这条路。
///
/// 三个必须说清楚的事，都摆在最上面：
/// 1. 锁定时机器人会关掉唤醒词 —— 它听不见了，只能在这里解除；
/// 2. 儿童时间结束会**自动转成锁定**，不是简单结束；
/// 3. 锁定期间通话 / 巡逻 / 投屏会先做完再锁，不会把正在打的电话掐断。
struct ParentalView: View {
    @EnvironmentObject private var homecam: HomecamModel
    @EnvironmentObject private var more: MoreService

    @State private var childMinutes = 30
    @State private var lockMinutes = 10
    @State private var tts = ParentalControl.ttsPresets[0]
    @State private var customTTS = ""
    @State private var confirmingStart = false
    @State private var confirmingFinish = false

    private var endpoint: CloudEndpoint? {
        try? CloudEndpoint(settings: homecam.settings)
    }

    private var finalTTS: String {
        let custom = customTTS.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? tts : custom
    }

    var body: some View {
        Form {
            warningSection
            childSection
            lockSection
            ttsSection
            actionSection
            if !more.parentMessage.isEmpty {
                Section {
                    Text(more.parentMessage)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                } header: {
                    Text("上一句")
                }
            }
        }
        .navigationTitle("家长监护")
        .navigationBarTitleDisplayMode(.inline)
        .alert("现在开始限制？", isPresented: $confirmingStart) {
            Button("开始", role: .destructive) {
                Task { await send(ParentalControl.start) }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("机器人可用 \(childMinutes) 分钟后自动锁定 \(lockMinutes) 分钟。锁定期间它会听不见唤醒词。")
        }
        .alert("解除锁定？", isPresented: $confirmingFinish) {
            Button("解除", role: .destructive) {
                Task { await send(ParentalControl.finish) }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("解除后机器人的唤醒词会恢复，孩子可以继续和它说话。")
        }
    }

    // MARK: 提醒

    private var warningSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("锁定期间它听不见你叫它", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.orange)
                Text("机器人会关掉唤醒词，屏幕只显示倒计时。官方原话是「可在手机上解除家长监护锁定以唤醒 Zenbo」—— 也就是说只有这一页能把它叫回来。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("儿童时间结束会自动转成锁定，不是简单结束。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: 档位

    private var childSection: some View {
        Section {
            Picker("儿童使用时间", selection: $childMinutes) {
                ForEach(ParentalControl.childOptions, id: \.self) { minutes in
                    Text("\(minutes) 分钟").tag(minutes)
                }
            }
        } footer: {
            Text("这段时间里机器人可以正常用，只是在倒计时。档位和官方一样：15 / 30 / 60 / 90 分钟。")
        }
    }

    private var lockSection: some View {
        Section {
            Picker("之后锁定", selection: $lockMinutes) {
                ForEach(ParentalControl.lockOptions, id: \.self) { minutes in
                    Text("\(minutes) 分钟").tag(minutes)
                }
            }
        } footer: {
            Text("官方档位：10 / 20 / 30 / 60 分钟。正在通话或巡逻时，会等这些结束再锁。")
        }
    }

    private var ttsSection: some View {
        Section {
            Picker("锁定前说一句", selection: $tts) {
                ForEach(ParentalControl.ttsPresets, id: \.self) { line in
                    Text(line).tag(line)
                }
            }
            TextField("或者自己写一句（留空用上面选的）", text: $customTTS, axis: .vertical)
                .lineLimit(1...3)
        } header: {
            Text("传话")
        } footer: {
            Text("时间到时 Zenbo 会把这句话说给孩子听。五句预设都是官方自带的。")
        }
    }

    // MARK: 动作

    private var actionSection: some View {
        Section {
            Button {
                confirmingStart = true
            } label: {
                Label("开启家长监护", systemImage: "timer")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(more.parentBusy || endpoint == nil)

            Button(role: .destructive) {
                confirmingFinish = true
            } label: {
                Label("解除锁定", systemImage: "lock.open")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(more.parentBusy || endpoint == nil)

            Button {
                Task { await send(ParentalControl.ready) }
            } label: {
                Label("只读检查状态", systemImage: "stethoscope")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(more.parentBusy || endpoint == nil)

            if more.parentBusy {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在发给机器人…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text(endpoint == nil
                 ? "假云端地址无效，去设置里检查主机和端口。"
                 : "消息经假云端投到 MQTT，机器人自己执行。发完不会立刻有画面变化，等它下一次唤醒或倒计时开始。")
        }
    }

    private func send(_ category: String) async {
        guard let endpoint else {
            more.parentMessage = "假云端地址无效，去设置里检查主机和端口。"
            return
        }
        await more.sendParental(
            category: category,
            childMinutes: childMinutes,
            lockMinutes: lockMinutes,
            tts: finalTTS,
            endpoint: endpoint,
            trust: homecam.settings.trustSelfSigned
        )
    }
}
