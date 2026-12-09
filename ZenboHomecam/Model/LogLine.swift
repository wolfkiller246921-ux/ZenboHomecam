import SwiftUI

enum LogKind {
    case info
    case outbound
    case inbound
    case error
}

struct LogLine: Identifiable {
    let id = UUID()
    let time: String
    let text: String
    /// Untruncated line. The on-screen pane may show a shorter `text`.
    let fullText: String
    let kind: LogKind

    var display: String { "\(time)  \(text)" }
    var copyText: String { "\(time)  \(fullText)" }

    var tint: Color {
        switch kind {
        case .info: return .secondary
        case .outbound: return Color(red: 0.36, green: 0.62, blue: 0.95)
        case .inbound: return Color(red: 0.25, green: 0.62, blue: 0.40)
        case .error: return Color(red: 0.86, green: 0.28, blue: 0.24)
        }
    }
}
