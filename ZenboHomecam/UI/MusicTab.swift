import SwiftUI

struct MusicTab: View {
    @EnvironmentObject private var robot: RobotService
    @State private var dragging = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchBar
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
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Toggle("机器人放", isOn: $robot.playOnRobot)
                        .toggleStyle(.button)
                        .font(.caption)
                }
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            TextField("歌名、歌手或“儿歌/热歌”", text: $robot.query)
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
        .padding(.vertical, 8)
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
                        Text(song.artist.isEmpty ? song.source : song.artist)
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

    private var playerBar: some View {
        VStack(spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(robot.nowTitle.isEmpty ? "没有在放" : robot.nowTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(robot.nowArtist)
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
                    dragging = editing
                    if !editing {
                        Task { await robot.seek(toMilliseconds: robot.positionMs) }
                    }
                }
            )
            HStack(spacing: 18) {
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
                    Stepper("\(robot.musicVolume)", value: Binding(
                        get: { robot.musicVolume },
                        set: { value in Task { await robot.setMusicVolume(value) } }
                    ), in: 0...max(robot.volumeMax, 1))
                    .labelsHidden()
                    Text("\(robot.musicVolume)/\(robot.volumeMax)")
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
