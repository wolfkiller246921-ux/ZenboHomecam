import SwiftUI

/// 全局色板与字号（UI v2）。
///
/// 之前五个文件里混着五种蓝（`0,165,248` / `0,120,200` / `.blue` / `.accentColor` / 官方 `#005ADF`），
/// 加橙加玫红，没有统一。这里收成一套，新代码只从这里取色。
enum ZTheme {
    /// 官方品牌蓝 #005ADF：只给"当前最重要的那一个动作"。
    static let brand = Color(red: 0.0, green: 0.353, blue: 0.875)
    /// 品牌蓝的浅色描边。
    static let brandSoft = Color(red: 0.0, green: 0.353, blue: 0.875).opacity(0.22)
    /// 异常提示：底 #FFF4E6、字 #B36B00。
    static let warnBg = Color(red: 1.0, green: 0.957, blue: 0.902)
    static let warnFg = Color(red: 0.702, green: 0.42, blue: 0.0)
    /// 主入口卡的阴影（蓝，向下压）。
    static let cardShadow = Color(red: 0.0, green: 0.353, blue: 0.875).opacity(0.35)

    /// 三档文字色，别再用 .secondary/.tertiary 随手取。
    static func sub(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.68) : Color(white: 0.42)
    }
    static func faint(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.5) : Color(white: 0.62)
    }
}

/// 设置页那种"图标 + 主标 + 副标 + ›"的一行。
struct SettingsRow: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 29, height: 29)
                .background(tint, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}
