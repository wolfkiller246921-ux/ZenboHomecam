import SwiftUI

/// 【0.6.35】家人人脸库管理：官方本地人脸库（/sdcard/.faceData，不上云）。
///
/// 对应机器人 8765 的 /vface/list、/vface/enroll、/vface/stat、/vface/delete。
/// 录入时机器人屏幕会进入官方录入界面，被录的人要站到镜头前配合。
struct FamilyFacesView: View {
    @EnvironmentObject private var more: MoreService
    @EnvironmentObject private var robot: RobotService

    @State private var name = ""
    @State private var pendingDelete: FamilyFaceItem?

    var body: some View {
        List {
            enrollSection
            listSection
        }
        .navigationTitle("家人人脸")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await more.attach(host: robot.host, port: robot.port, password: robot.password)
            await more.refreshFaceList()
            await more.refreshFaceStat()
        }
        .task(id: more.faceEnrollRunning) {
            while more.faceEnrollRunning && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await more.refreshFaceStat()
            }
        }
        .confirmationDialog(
            pendingDelete.map { "删除人脸「\($0.id)」？" } ?? "",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let item = pendingDelete {
                Button("删除", role: .destructive) {
                    pendingDelete = nil
                    Task { await more.deleteFace(item.id) }
                }
                Button("取消", role: .cancel) { pendingDelete = nil }
            }
        }
    }

    // MARK: 录入

    private var enrollSection: some View {
        Section {
            TextField("称呼（如 甜馨 / 爸爸 / 妈妈）", text: $name)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button {
                Task {
                    _ = await more.enrollFace(name)
                    await more.refreshFaceStat()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.plus")
                    Text("开始录入")
                    Spacer()
                    if more.faceEnrollRunning { ProgressView() }
                }
            }
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            if !more.faceEnrollState.isEmpty {
                Text(more.faceEnrollState)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                Task { await more.refreshFaceStat() }
            } label: {
                Label("刷新录入进度", systemImage: "arrow.clockwise")
            }
        } header: {
            Text("录入新的人脸")
        } footer: {
            Text("点开始后机器人屏幕会进入官方录入界面，请本人站在机器人前约 1 米、正对镜头按屏幕提示配合。人脸特征只保存在机器人本地，不上传云端。")
        }
    }

    // MARK: 人脸库

    private var listSection: some View {
        Section {
            Button {
                Task { await more.refreshFaceList() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "person.2")
                    Text("刷新人脸库")
                    Spacer()
                    if more.faceListLoading { ProgressView() }
                }
            }
            if more.faceList.isEmpty {
                Text(more.faceListMessage.isEmpty ? "人脸库是空的" : more.faceListMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(more.faceList) { item in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.id)
                                .font(.callout.weight(.medium))
                                .textSelection(.enabled)
                            Text("回执值 \(item.value)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button(role: .destructive) {
                            pendingDelete = item
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                if !more.faceListMessage.isEmpty {
                    Text(more.faceListMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("人脸库")
        } footer: {
            Text("列表键值直接来自机器人回执。录入后就能看到 uuid/编号 对应关系，名字映射待录入后确认。")
        }
    }
}
