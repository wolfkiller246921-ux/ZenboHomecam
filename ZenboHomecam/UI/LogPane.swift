import SwiftUI

struct LogPane: View {
    let lines: [LogLine]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(lines) { line in
                        Text(line.display)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(line.tint)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .id(line.id)
                    }
                }
                .padding(10)
            }
            .onChange(of: lines.last?.id) { _, _ in
                guard let id = lines.last?.id else { return }
                withAnimation(.linear(duration: 0.12)) {
                    proxy.scrollTo(id, anchor: .bottom)
                }
            }
        }
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
