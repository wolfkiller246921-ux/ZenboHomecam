import SwiftUI

/// 技能页：把机器人 `/skills` 返回的清单按组渲染成按钮，点一下真的执行。
///
/// 分组由机器人侧给（互动 / 内容 / 工具 / 娱乐 / 系统），App 不自己分类，
/// 免得两边各有一套说法。念文字因为需要输入框，单独做成上面一块。
struct SkillsView: View {
    @EnvironmentObject private var more: MoreService

    @State private var pending: SkillItem?
    @State private var reply = ""

    var body: some View {
        List {
            stopSection
            saySection
            remindSection
            if !reply.isEmpty {
                Section {
                    Text(reply)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } header: {
                    Text("上一句")
                }
            }
            ForEach(visibleGroups) { group in
                Section(group.name) {
                    ForEach(group.items) { item in
                        Button {
                            tap(item)
                        } label: {
                            row(item)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if !more.skillMessage.isEmpty {
                Section {
                    Text(more.skillMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .navigationTitle("技能")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await more.loadSkills() }
        .task {
            if more.skillGroups.isEmpty { await more.loadSkills() }
        }
        .confirmationDialog(
            pending.map { "让机器人「\($0.name)」？" } ?? "",
            isPresented: Binding(
                get: { pending != nil },
                set: { if !$0 { pending = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let item = pending {
                Button(item.name) {
                    let key = item.key
                    pending = nil
                    Task {
                        // 「过来」走受控自动开闸（临时借 60 秒总闸），其余走普通技能。
                        reply = key == "come" ? await more.comeAuto() : await more.runSkill(key)
                    }
                }
                Button("取消", role: .cancel) { pending = nil }
            }
        } message: {
            if pending?.key == "come" {
                Text("会临时打开「允许移动」60 秒让它走过来，到点自动关。电量低于 20% 或正在充电时不会执行。请清空它面前的路。")
            } else {
                Text("这一项会让机器人真的走动（或改变它的状态），确认周围没有障碍、有人在旁边。")
            }
        }
    }

    // MARK: 念文字

    // MARK: 总停止

    /// 一键收场：停掉跟随/手势/派对/故事/音乐，并把机器人拉回大眼睛。
    ///
    /// 走机器人 `/home`：内部点名回 `com.asus.robotlauncher.RobotModeActivity`
    /// （发 CATEGORY_HOME 会掉到普通安卓桌面、表情消失），
    /// 同时清掉「应用保护窗」和「表情让位」，所以按了真的会动。
    private var stopSection: some View {
        Section {
            Button(role: .destructive) {
                Task { reply = await more.stopAll() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "stop.circle.fill")
                    Text("总停止 / 回表情")
                        .font(.callout.weight(.semibold))
                    Spacer()
                }
            }
        } footer: {
            Text("停掉所有正在进行的动作（跟随、手势、派对、故事、音乐），并把机器人拉回大眼睛。不动音量、不改设置。")
        }
    }

    /// 提醒：官方 `com.asus.robot.reminder` 已禁用，这里用我们自己的实现
    /// （AlarmManager 定时 + 悬浮窗，重启后会自动重挂）。
    private var remindSection: some View {
        Section {
            Stepper(value: $more.remindMinutes, in: 1...720, step: 5) {
                Text("\(more.remindMinutes) 分钟后")
                    .font(.callout.weight(.medium))
            }
            TextField("提醒什么（比如：喝水）", text: $more.remindText)
            Button {
                Task { reply = await more.setReminder() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "bell.badge")
                    Text("定这个提醒")
                    Spacer()
                }
            }
            .disabled(more.remindText.trimmingCharacters(in: .whitespaces).isEmpty)
        } header: {
            Text("提醒（自己实现的）")
        } footer: {
            Text("官方的提醒程序已停用。定下来会立刻在机器人屏幕上弹一个倒计时窗，到点变成「已过多久」，点「知道了」才消失；机器人重启也会重新挂上。")
        }
    }

    private var saySection: some View {
        Section {
            TextField("要念的文字", text: $more.sayText, axis: .vertical)
                .lineLimit(2...5)
            HStack(spacing: 12) {
                Button {
                    Task { reply = await more.sayTextOnRobot() }
                } label: {
                    Label("念出来", systemImage: "speaker.wave.2.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(more.sayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    Task { reply = await more.stopSaying() }
                } label: {
                    Label("停止", systemImage: "stop.fill")
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }
            if !more.sayMessage.isEmpty {
                Text(more.sayMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("念文字")
        } footer: {
            Text("走官方 TTS，和它平时说话是同一个嗓子。长文字也能念，不用分段。")
        }
    }

    // MARK: 行

    private func row(_ item: SkillItem) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .foregroundStyle(.primary)
                if !item.hint.isEmpty {
                    Text(item.hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if more.runningKey == item.key {
                ProgressView()
            } else if item.movesRobot {
                // 会走动的技能给个脚印，点之前心里有数
                Image(systemName: "figure.walk")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        .contentShape(Rectangle())
    }

    private func tap(_ item: SkillItem) {
        if item.movesRobot {
            pending = item
        } else {
            Task { reply = await more.runSkill(item.key) }
        }
    }

    /// 念文字那两条已经由上面的输入框承担，这里不再重复列一遍。
    private var visibleGroups: [SkillGroup] {
        more.skillGroups.compactMap { group in
            // say / remind 都有自己的输入区，不在列表里重复出现
            let items = group.items.filter { $0.kind != "say" && $0.kind != "remind" }
            return items.isEmpty ? nil : SkillGroup(name: group.name, items: items)
        }
    }
}
