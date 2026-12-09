import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var model: HomecamModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                statusCard
                if model.isInCall {
                    RobotVideoView(track: model.remoteVideoTrack)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .frame(minHeight: 180)
                        .background(Color.black, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    ControlPads()
                    hangupButton
                } else {
                    robotCard
                    callButton
                    Text("不要同时打开 8765 看家，相机会被占住。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                LogPane(lines: model.logs)
                    .frame(height: 120)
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

    private var callButton: some View {
        Button(action: model.startCall) {
            Text("看家/呼叫")
                .font(.title2.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        }
        .buttonStyle(.borderedProminent)
        .tint(Color(red: 0.91, green: 0.49, blue: 0.20))
        .disabled(!model.canCall)
    }

    private var hangupButton: some View {
        Button(role: .destructive, action: model.hangup) {
            Text("挂断")
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
        .buttonStyle(.borderedProminent)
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
