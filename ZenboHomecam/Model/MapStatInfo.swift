import UIKit

/// 建图状态（对应机器人 8765 `/mapstat`）。
///
/// 2026-12-10 新加了三项，都是从官方实现里抄过来的：
/// - `kfDistM`：与上一个关键帧的直线距离。官方精准模式 1.5m、普通模式 3.0m 就提示"太远了"
///   （`DirectControlFragment.java:1757 / 1772`）。建图糊八成就是走太快没打点。
/// - `errCode` / `errText`：官方把原始 errorId 归成 100~104 五个面向用户的码
///   （`CalleeActivity.java:705~740`），我们翻成中文。
struct MapStatInfo {
    var running = false
    var stateName = ""
    var submapKey = -1
    var kfCur = 0
    var kfTotal = 0
    var poseCount = 0
    var poseX = 0.0
    var poseY = 0.0
    var poseTheta = 0.0
    var poseScale = 0.0
    var driveArmed = false
    var mapImageOk = false
    var kfDistM = 0.0
    var kfHasMark = false
    var kfLimitM = 1.5
    var kfDistWarn = false
    var errCode = 0
    var errText = ""
    var planningCount = 0

    init() {}

    init(_ d: [String: Any]) {
        running = d["running"] as? Bool ?? false
        stateName = d["stateName"] as? String ?? ""
        submapKey = num(d["submapKey"])
        kfCur = num(d["kfCur"])
        kfTotal = num(d["kfTotal"])
        poseCount = num(d["poseCount"])
        if let p = d["pose"] as? [String: Any] {
            poseX = dbl(p["x"])
            poseY = dbl(p["y"])
            poseTheta = dbl(p["theta"])
            poseScale = dbl(p["scale"])
        }
        driveArmed = d["driveArmed"] as? Bool ?? false
        mapImageOk = d["mapImageOk"] as? Bool ?? false
        kfDistM = dbl(d["kfDistM"])
        kfHasMark = d["kfHasMark"] as? Bool ?? false
        kfLimitM = d["kfLimitM"] == nil ? 1.5 : dbl(d["kfLimitM"])
        kfDistWarn = d["kfDistWarn"] as? Bool ?? false
        errCode = num(d["errCode"])
        errText = d["errText"] as? String ?? ""
        planningCount = num(d["planningCount"])
    }

    /// 一句话状态，和网页端 `/mapstat` 显示的一致。
    var summary: String {
        var s = "状态 \(stateName.isEmpty ? "?" : stateName)"
        if running { s += " · 建图中" }
        if submapKey >= 0 { s += " · 子图 \(submapKey)" }
        s += " · 关键帧 \(kfCur)/\(kfTotal)"
        if !driveArmed { s += " · 未开「允许移动」" }
        return s
    }

    /// 与上一点的距离文案。没打过点时返回 nil。
    var distanceText: String? {
        guard kfHasMark else { return nil }
        return String(format: "与上一点 %.2f m（上限 %.1f m）", kfDistM, kfLimitM)
    }
}

private func num(_ any: Any?) -> Int {
    if let n = any as? Int { return n }
    if let n = any as? Double { return Int(n) }
    if let n = any as? NSNumber { return n.intValue }
    if let s = any as? String, let n = Int(s) { return n }
    return 0
}

private func dbl(_ any: Any?) -> Double {
    if let n = any as? Double { return n }
    if let n = any as? Int { return Double(n) }
    if let n = any as? NSNumber { return n.doubleValue }
    if let s = any as? String, let n = Double(s) { return n }
    return 0
}

/// 官方地图配色：白→灰(127)、黑→白、其他→黑。
///
/// 这是把 PGM 灰度图（0=占用、254=空闲）翻成"深色底 + 白色墙 + 灰色地面"的标准做法，
/// 抄自 `BitmapUtil.changeBitmapColor()`。照这套做，看到的地图和官方 App 一模一样。
func officialMapColors(_ image: UIImage) -> UIImage {
    guard let cg = image.cgImage else { return image }
    let w = cg.width
    let h = cg.height
    guard w > 0, h > 0 else { return image }
    let bytesPerRow = w * 4
    let total = bytesPerRow * h
    // 用显式指针而不是 &[UInt8]：CGContext 会在作用域内持续持有这块内存，
    // 传数组的临时指针属于未定义行为，容易偶发崩溃。
    let raw = UnsafeMutableRawPointer.allocate(byteCount: total, alignment: 4)
    defer { raw.deallocate() }
    raw.initializeMemory(as: UInt8.self, repeating: 0, count: total)
    let space = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: raw,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return image }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    let buf = raw.bindMemory(to: UInt8.self, capacity: total)
    var i = 0
    while i < total {
        let r = buf[i], g = buf[i + 1], b = buf[i + 2]
        if r > 190, g > 190, b > 190 {
            buf[i] = 127; buf[i + 1] = 127; buf[i + 2] = 127      // 白 → 灰（可走）
        } else if r < 70, g < 70, b < 70 {
            buf[i] = 255; buf[i + 1] = 255; buf[i + 2] = 255      // 黑 → 白（墙）
        } else {
            buf[i] = 0; buf[i + 1] = 0; buf[i + 2] = 0            // 其他 → 黑（未知）
        }
        i += 4
    }
    guard let out = ctx.makeImage() else { return image }
    return UIImage(cgImage: out)
}
