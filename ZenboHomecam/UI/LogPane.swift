import SwiftUI
import UIKit

struct LogPane: View {
    let lines: [LogLine]
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("日志")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(copied ? "已复制" : "复制日志") {
                    UIPasteboard.general.string = lines.map(\.copyText).joined(separator: "\n")
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        copied = false
                    }
                }
                .font(.caption.weight(.semibold))
                .disabled(lines.isEmpty)
            }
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
        }
        .padding(8)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
