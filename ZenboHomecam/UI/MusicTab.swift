import SwiftUI

struct MusicTab: View {
    @EnvironmentObject private var robot: RobotService

    private let sources: [(String, String)] = [
        ("local", "本机"),
        ("nas", "NAS 曲库"),
        ("netease", "网易云"),
        ("auto", "自动"),
    ]

    private let shortcuts = ["儿歌", "热歌", "经典", "轻音乐", "英文", "钢琴"]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchBar
                sourcePicker
                shortcutRow
                if !robot.lastError.isEmpty {
                    Text(robot.lastError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 6)
                }
                list
                playerBar
            }
            .navigationTitle("音乐")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                if !robot.searched {
                    await robot.search()
                }
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            TextField("歌名、歌手，或“儿歌 / 热歌”", text: $robot.query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(10)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onSubmit { Task { await robot.search() } }
            Button {
                Task { await robot.search() }
            } label: {
                Image(systemName: robot.loadingSongs ? "hourglass" : "magnifyingglass")
                    .frame(width: 44, height: 44)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .foregroundStyle(.white)
            }
            .disabled(robot.loadingSongs)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    private var sourcePicker: some View {
        Picker("来源", selection: Binding(
            get: { robot.musicSource },
            set: { value in
                robot.musicSource = value
                Task { await robot.search() }
            }
        )) {
            ForEach(sources.indices, id: \.self) { index in
                Text(sources[index].1).tag(sources[index].0)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private var shortcutRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(shortcuts, id: \.self) { word in
                    Button {
                        robot.query = word
                        Task { await robot.search() }
                    } label: {
                        Text(word)
                            .font(.caption)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color(.secondarySystemBackground), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
        }
        .padding(.bottom, 6)
    }

    private var list: some View {
        List(robot.songs) { song in
            Button {
                Task { await robot.play(song) }
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title)
                            .font(.subheadline)
                            .lineLimit(1)
                        Text(subtitle(song))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if song.title == robot.nowTitle {
                        Image(systemName: "speaker.wave.2.fill")
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .listStyle(.plain)
    }

    private func subtitle(_ song: Song) -> String {
        var parts: [String] = []
        if !song.artist.isEmpty { parts.append(song.artist) }
        parts.append(song.local ? "机器人本机" : (song.source == "nas" ? "NAS 曲库" : "网络"))
        return parts.joined(separator: " · ")
    }

    private var playerBar: some View {
        VStack(spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(robot.nowTitle.isEmpty ? "没有在放" : robot.nowTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(robot.preparing ? "正在准备…" : robot.nowArtist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text("\(timeText(robot.positionMs)) / \(timeText(robot.durationMs))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { Double(robot.positionMs) },
                    set: { robot.positionMs = Int($0) }
                ),
                in: 0...Double(max(robot.durationMs, 1)),
                onEditingChanged: { editing in
                    if !editing {
                        Task { await robot.seek(toMilliseconds: robot.positionMs) }
                    }
                }
            )
            HStack(spacing: 16) {
                Button { Task { await robot.previous() } } label: {
                    Image(systemName: "backward.fill")
                }
                Button { Task { await robot.togglePause() } } label: {
                    Image(systemName: robot.playing && !robot.paused ? "pause.circle.fill" : "play.circle.fill")
                        .font(.title)
                }
                Button { Task { await robot.next() } } label: {
                    Image(systemName: "forward.fill")
                }
                Button { Task { await robot.stopMusic() } } label: {
                    Image(systemName: "stop.fill")
                }
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "speaker.fill").font(.caption)
                    Slider(
                        value: Binding(
                            get: { Double(robot.robotVolume) },
                            set: { robot.robotVolume = Int($0) }
                        ),
                        in: 0...Double(max(robot.volumeMax, 1)),
                        onEditingChanged: { editing in
                            if !editing {
                                Task { await robot.setRobotVolume(robot.robotVolume) }
                            }
                        }
                    )
                    .frame(width: 110)
                    Text("\(robot.robotVolume)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground))
    }

    private func timeText(_ ms: Int) -> String {
        guard ms > 0 else { return "0:00" }
        let total = ms / 1000
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
