import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var model: HomecamModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                ScrollView {
                    VStack(spacing: 12) {
                        statusCard
                        robotCard
                        actionButtons
                        phase2Stub
                        Text("转头和行走在 Phase 3，走 DataChannel（head_*_event_down / body_*_event_down），这一页不会把指令发给机器人。不要同时打开 8765 看家，相机会被占住。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                LogPane(lines: model.logs)
                    .frame(height: 230)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .navigationTitle("Zenbo 看家")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(model.connectTitle) {
                        model.toggleConnection()
                    }
                    .disabled(model.phase == .contacting)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("设置")
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(model: model)
            }
            .onChange(of: model.settings) { _, _ in
                model.persistSettings()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    model.noteBackground()
                }
            }
        }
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
            Text("本次呼叫：\(model.settings.callStyle.title)")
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

    private var actionButtons: some View {
        VStack(spacing: 10) {
            Button(action: model.startCall) {
                Text("看家/呼叫")
                    .font(.title2.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(red: 0.91, green: 0.49, blue: 0.20))
            .disabled(!model.canCall)

            if model.isInCall {
                Button(role: .destructive, action: model.hangup) {
                    Text("挂断")
                        .font(.title3.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var phase2Stub: some View {
        DisclosureGroup("Phase 2 信令桩（send_msg）") {
            VStack(alignment: .leading, spacing: 8) {
                Text("最近的 send_msg_client")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(model.lastInboundSignaling)
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                TextField("JSON", text: $model.outboundSignaling, axis: .vertical)
                    .font(.caption.monospaced())
                    .lineLimit(2...4)
                Button("发送 send_msg") {
                    model.sendPhase2Stub()
                }
                .disabled(model.clientMissing)
            }
            .padding(.top, 6)
        }
        .font(.subheadline)
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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

private extension HomecamModel {
    var clientMissing: Bool {
        switch phase {
        case .idle, .contacting, .failed: return true
        default: return false
        }
    }
}
