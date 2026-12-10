import AVKit
import Photos
import SwiftUI

/// 相册：机器人拍的照片和录像截图，全部来自假云端的 `/api/FS/getfilelist`。
///
/// 这里**不碰机器人 8765 的相机接口**。看家正在用时相机被 RTC 占着，
/// 走 FS 接口读已经上传的文件，两边不打架。
struct AlbumView: View {
    @EnvironmentObject private var homecam: HomecamModel
    @EnvironmentObject private var more: MoreService

    @State private var selected: PhotoItem?
    @State private var note = ""

    private var endpoint: CloudEndpoint? {
        try? CloudEndpoint(settings: homecam.settings)
    }

    private let columns = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
    ]

    var body: some View {
        ScrollView {
            if more.photos.isEmpty {
                emptyState
            } else {
                VStack(spacing: 6) {
                    // 【2026-12-10】说清楚这里的范围：只列"传到假云端的那部分"，
                    // 不是机器人整本相册。用户已经发现两边数量对不上。
                    Text("这里只列看家截图与录像（上传到假云端的那部分）；机器人自己相册里的其它照片不在这里。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(more.photos) { photo in
                            cell(photo)
                                .onTapGesture { selected = photo }
                        }
                    }
                    .padding(6)
                }
            }
        }
        .navigationTitle("相册")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task {
            if more.photos.isEmpty { await load() }
        }
        .fullScreenCover(item: $selected) { photo in
            detail(photo)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(more.albumLoading ? "正在取相册…" : "还没有照片")
                .font(.headline)
            Text(more.albumMessage.isEmpty
                 ? "看家截图、机器人拍的照片，上传完成后会出现在这里。"
                 : more.albumMessage)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button("刷新") {
                Task { await load() }
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    private func cell(_ photo: PhotoItem) -> some View {
        ZStack {
            Rectangle()
                .fill(Color(.secondarySystemBackground))
            if photo.isVideo {
                // 有封面帧就显示封面 + 播放角标；没有就退回胶片图标。
                if let thumb = more.videoThumbs[photo.fileUUID] {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .overlay(alignment: .bottomLeading) {
                            Image(systemName: "play.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(6)
                        }
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: "film")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        Text("视频")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if let image = more.images[photo.fileUUID] {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if more.loadingImage == photo.fileUUID {
                ProgressView()
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.tertiary)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func detail(_ photo: PhotoItem) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if photo.isVideo {
                if let url = more.videoFiles[photo.fileUUID] {
                    VideoPlayer(player: AVPlayer(url: url))
                        .ignoresSafeArea()
                } else if more.loadingVideo == photo.fileUUID {
                    VStack(spacing: 8) {
                        ProgressView().tint(.white)
                        Text("正在取录像…").font(.footnote).foregroundStyle(.white.opacity(0.7))
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "film")
                            .font(.largeTitle)
                            .foregroundStyle(.white.opacity(0.7))
                        Text("这一段是录像")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Button("加载并播放") {
                            Task { _ = await loadVideo(photo) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            } else if let image = more.images[photo.fileUUID] {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView()
                    .tint(.white)
            }
            VStack {
                HStack {
                    Button {
                        selected = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .padding(10)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                    Spacer()
                    if photo.isVideo, more.videoFiles[photo.fileUUID] != nil {
                        Button {
                            if let url = more.videoFiles[photo.fileUUID] { saveVideo(url) }
                        } label: {
                            Image(systemName: "square.and.arrow.down")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .padding(10)
                                .background(.black.opacity(0.45), in: Circle())
                        }
                    } else if let image = more.images[photo.fileUUID] {
                        Button {
                            save(image)
                        } label: {
                            Image(systemName: "square.and.arrow.down")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .padding(10)
                                .background(.black.opacity(0.45), in: Circle())
                        }
                    }
                }
                .padding(16)
                Spacer()
                VStack(spacing: 4) {
                    if !photo.time.isEmpty {
                        Text(photo.time)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    if !note.isEmpty {
                        Text(note)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                    }
                }
                .padding(.bottom, 24)
            }
        }
        .task {
            if photo.isVideo, more.videoFiles[photo.fileUUID] == nil {
                _ = await loadVideo(photo)
            }
        }
    }

    private func loadVideo(_ photo: PhotoItem) async -> URL? {
        guard let endpoint else { return nil }
        return await more.loadVideo(
            photo,
            endpoint: endpoint,
            trust: homecam.settings.trustSelfSigned
        )
    }

    private func saveVideo(_ url: URL) {
        note = "正在存…"
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in note = "没有相册权限，去系统设置里打开" }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            } completionHandler: { ok, error in
                Task { @MainActor in
                    note = ok ? "已存到手机相册" : "保存失败：\(error?.localizedDescription ?? "未知原因")"
                }
            }
        }
    }

    private func load() async {
        guard let endpoint else {
            more.albumMessage = "假云端地址无效，去设置里检查主机和端口。"
            return
        }
        await more.loadAlbum(endpoint: endpoint, trust: homecam.settings.trustSelfSigned)
    }

    private func save(_ image: UIImage) {
        note = "正在存…"
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in note = "没有相册权限，去系统设置里打开" }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            } completionHandler: { ok, error in
                Task { @MainActor in
                    if ok {
                        note = "已存到手机相册"
                    } else {
                        note = "保存失败：\(error?.localizedDescription ?? "未知原因")"
                    }
                }
            }
        }
    }
}
