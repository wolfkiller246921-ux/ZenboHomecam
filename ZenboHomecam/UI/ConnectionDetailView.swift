import SwiftUI

/// 连接详情（UI v2 新页）。
///
/// 原来这些东西全挤在首页一张卡里：状态点、phase、端点 URL、CUSID、signalNote、
/// callIssue、failureMessage。日常只有"在线/不在线"有用，其余都是排障时才看的。
/// 现在收进这里，首页只留一行状态。
struct ConnectionDetailView: View {
    @EnvironmentObject private var model: HomecamModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(statusColor)
                                .frame(width: 14, height: 14)
                            Text(model.phase.title)
                                .font(.system(size: 19, weight: .bold))
                            if model.phase == .contacting {
                                ProgressView()
                            }
                            Spacer()
                        }
                        Text(oneLiner)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let issue = model.callIssue {
                            Text(issue)
                                .font(.footnote)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 4)

                    HStack(spacing: 10) {
                        Button {
                            model.toggleConnection()
                        } label: {
                            Text(model.connectTitle)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ZTheme.brand)
                        .disabled(model.phase == .contacting)

                        Button(role: .destructive) {
                            model.disconnect()
                        } label: {
                            Text("断开")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.phase == .idle)
                    }
                    .font(.callout)
                }

                Section("链路") {
                    row("主机", endpointLine, mono: true)
                    row("CUSID", model.cusId, mono: true)
                    row("机器人", model.settings.robotUID, mono: true)
                    if let room = model.currentRoom {
                        row("房间", room, mono: true)
                    }
                    row("说明", model.signalNote, mono: false)
                }

                Section("日志") {
                    LogPane(lines: model.logs)
                        .frame(height: 150)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                }
            }
            .navigationTitle("连接详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func row(_ title: String, _ value: String, mono: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(title)
            Spacer(minLength: 12)
            Text(value.isEmpty ? "—" : value)
                .font(mono ? .footnote.monospaced() : .footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }

    private var oneLiner: String {
        if let failure = model.failureMessage { return failure }
        switch model.phase {
        case .idle: return "还没连上信令。点「连接」开始。"
        case .contacting: return "正在连假云端的 socket.io…"
        case .authenticated: return "信令正常，可以发起呼叫。"
        case .calling: return "已发出呼叫，等机器人应答。"
        case .robotReady: return "机器人已就绪，正在协商媒体。"
        case .answered: return "通话中。"
        case .failed: return "连接失败了，看下面的日志。"
        }
    }

    private var endpointLine: String {
        let host = CloudEndpoint.normalizeHost(
            model.settings.domainOverride.isEmpty ? model.settings.host : model.settings.domainOverride
        )
        let shown = host.isEmpty ? "未填写主机" : host
        return "https://\(shown):\(model.settings.port)"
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
