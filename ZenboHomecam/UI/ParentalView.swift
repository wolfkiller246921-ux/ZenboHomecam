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
    @EnvironmentObject private var robot: RobotService

    @State private var childMinutes = 30
    @State private var lockMinutes = 10
    @State private var tts = ParentalControl.ttsPresets[0]
    @State private var customTTS = ""
    @State private var confirmingStart = false
    @State private var confirmingLock = false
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
            stateSection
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
        .task { await refreshState() }
        .alert("开始儿童时间？", isPresented: $confirmingStart) {
            Button("开始", role: .destructive) {
                // 【2026-12-11】官方语义：READY = mode 1 = 儿童使用时间开始计时。
                // 之前这里发的是 START（= 立即锁定），所以点「开启」会跳过儿童阶段直接锁。
                Task { await send(ParentalControl.ready) }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("机器人可以正常使用 \(childMinutes) 分钟；时间到了会自己进入锁定 \(lockMinutes) 分钟，并播放你设的传话。锁定期间它听不见唤醒词。")
        }
        .alert("立即锁定机器人？", isPresented: $confirmingLock) {
            Button("锁定", role: .destructive) {
                Task { await send(ParentalControl.start) }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("不等儿童时间结束，马上锁定 \(lockMinutes) 分钟。锁定期间它听不见唤醒词，只能在这一页解除。")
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

    // MARK: 当前状态（只读）

    /// 机器人此刻是什么模式、还剩多久。
    ///
    /// 数据来源不是"猜"：机器人每次状态变化都会把
    /// `{mode, mode_start_time, limit_duration, lock_duration}` 上传到云端账本，
    /// 这里点「刷新」会先让机器人重传一次（只读广播），再把账本读回来。
    /// **表里没有记录 = 从没设过 = 空闲**，这是正常结果，不是读取失败。
    private var stateSection: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: stateIcon)
                    .foregroundStyle(stateColor)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(more.parentStateText)
                        .font(.callout.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    if more.parentMode == 2 {
                        Text("锁定期间唤醒词失效，只能在这一页解除。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)

            Button {
                Task { await refreshState() }
            } label: {
                HStack(spacing: 8) {
                    if more.parentStateLoading {
                        ProgressView()
                    }
                    Label("刷新状态（只读）", systemImage: "arrow.clockwise")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(more.parentStateLoading || endpoint == nil)
        } header: {
            Text("机器人当前状态")
        } footer: {
            Text("刷新只是让机器人把当前状态重传一次，不改任何设置、不说话、不弹窗。")
        }
    }

    private var stateIcon: String {
        switch more.parentMode {
        case 1: return "timer"
        case 2: return "lock.fill"
        default: return "checkmark.circle"
        }
    }

    private var stateColor: Color {
        switch more.parentMode {
        case 1: return .orange
        case 2: return .red
        default: return .green
        }
    }

    private func refreshState() async {
        guard let endpoint else {
            more.parentStateText = "假云端地址无效，去设置里检查主机和端口。"
            return
        }
        // 先取一次机器人的时钟：剩余时间要用它算，不能用手机时钟。
        await robot.refreshRobot()
        await more.refreshParental(
            endpoint: endpoint,
            trust: homecam.settings.trustSelfSigned,
            robotNowMs: robot.robotNowMs
        )
    }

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
                Label("开始儿童时间", systemImage: "timer")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(more.parentBusy || endpoint == nil)

            Button {
                confirmingLock = true
            } label: {
                Label("锁定机器人", systemImage: "lock.fill")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // 【2026-12-11 18:48】List 里的 Button 被 disabled 时不一定会自动变灰，
                    // 用户实测"点不了但看着像能点"。这里显式降色，让置灰肉眼可见。
                    .foregroundStyle(more.parentMode == 1 ? Color.secondary : Color.primary)
            }
            // 【2026-12-11 17:22】儿童时间进行中时置灰。
            // 官方 GcmEventService:481-508 规定：监护有效期内收到 START(mode2) 只会重传状态、
            // 不改 mode，所以这个按钮在儿童阶段点了也没反应，容易让人以为坏了。
            .disabled(more.parentBusy || endpoint == nil || more.parentMode == 1)

            if more.parentMode == 1 {
                Text("儿童时间进行中，无法直接锁定——时间到会自动转成锁定 \(lockMinutes) 分钟。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button(role: .destructive) {
                confirmingFinish = true
            } label: {
                Label("解除锁定", systemImage: "lock.open")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(more.parentBusy || endpoint == nil)

            // 【2026-12-10 删】这里原来有个「只读检查状态」按钮，发的是
            // ACTION_READY_PARENT_CONTROL。查机器人侧 GcmEventService:482-486 才确认：
            // READY 在官方语义里是 mode=1 = **真的进儿童模式**（写表、放 TTS、按包名禁用），
            // 只是 1 分钟档会自动恢复而已。它不是只读，放这里很危险 —— 已改成上面的
            // 「刷新状态（只读）」，走官方 exported 广播，只重传状态。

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
