import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var model: HomecamModel
    @Environment(\.scenePhase) private var scenePhase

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
            .navigationTitle(model.inCallFlow ? "" : "Zenbo 看家")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(model.inCallFlow ? .hidden : .visible, for: .navigationBar)
            .toolbar(model.inCallFlow ? .hidden : .visible, for: .tabBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(model.connectTitle) {
                        model.toggleConnection()
                    }
                    .disabled(model.phase == .contacting)
                }
            }
            .onChange(of: model.settings) { _, _ in
                model.persistSettings()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    model.noteForeground()
                } else {
                    model.noteBackground()
                }
            }
        }
    }

    private var idleContent: some View {
        VStack(spacing: 8) {
            statusCard
            robotCard
            callButtons
            Text("不要同时打开 8765 看家，相机会被占住。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            LogPane(lines: model.logs)
                .frame(height: 110)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
                Text(model.phase.title)
                    .font(.headline)
                Spacer()
                if model.phase == .contacting {
                    ProgressView()
                }
            }
            Text(endpointLine)
                .font(.subheadline.monospaced())
                .foregroundStyle(.secondary)
            Text("CUSID \(model.cusId)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            Text(model.signalNote)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            if let issue = model.callIssue {
                Text(issue)
                    .font(.subheadline)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let failure = model.failureMessage {
                Text(failure)
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var robotCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.robotNickname)
                .font(.title3.weight(.semibold))
            Text("上一次：\(model.settings.callStyle.title)")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("机器人 ID", text: $model.settings.robotUID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body.monospaced())
                .padding(10)
                .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if let room = model.currentRoom {
                Text(room)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// The official app has two separate entries: the home-camera call (drives
    /// and looks around) and the video phone (two-way picture, no driving).
    private var callButtons: some View {
        HStack(spacing: 12) {
            entryButton(
                title: "看家",
                subtitle: "看画面 · 转头 · 行走",
                icon: "house.fill",
                style: .homeCamera,
                tint: Color(red: 0.91, green: 0.49, blue: 0.20)
            )
            entryButton(
                title: "视频电话",
                subtitle: "双向画面 · 机器人要接",
                icon: "video.fill",
                style: .videoCall,
                tint: Color(red: 0.20, green: 0.52, blue: 0.96)
            )
        }
    }

    private func entryButton(
        title: String,
        subtitle: String,
        icon: String,
        style: CallStyle,
        tint: Color
    ) -> some View {
        Button {
            model.startCall(style: style)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.title3)
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.caption2)
                    .opacity(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
        .buttonStyle(.borderedProminent)
        .tint(tint)
        .disabled(!model.canCall)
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
        case .contacting: return .orange
        case .authenticated: return .green
        case .calling: return .orange
        case .robotReady, .answered: return .green
        case .failed: return .red
        }
    }
}
