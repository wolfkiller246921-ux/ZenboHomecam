# 静态审查：SlamService.swift / SlamView.swift · 2026-12-12

> 范围：`_homecam/ZenboHomecam/Model/SlamService.swift`(375 行)、`UI/SlamView.swift`(324 行)
> 方法：**逐行读代码 + 对着反编译源码核对协议**（没有编译、没有装机、没碰机器人）
> 目的：这两份是 0.6.9 之后改的、**从未编译过**的代码；上次 CI 连错 4 次。

---

## 一句话结论

**没有硬编译错误**（API、类型、可用性都核对过了），
但有 **1 个致命协议缺口 + 1 个嵌套导航问题**，两者都会让"链路明明通了、地图就是不出来"。

---

## A. 致命：地图同步的三段协议，一条都没实现

机器人推地图**不是**"发一条大 base64"，是**三段握手**（`slamremote/DirectControlFragment.java:560-640`、
`CalleeControlFragment.java:444-540` 两处一致）：

```
① 机器人 → "sync_data_size:N"            （N = 子图总数）
② 手机  → "sync_data_size_success"       ← 不回这条，机器人不往下发
③ 机器人 → "sync_data_from_zenbo:{json}"  每张子图一条，json 结构：
   {"sid":123,"uid":4,"index":0,"keyword":"客厅","bitmap":"<base64>","orientation":1.5707963}
④ 机器人 → "sync_scan_position_from_zenbo:[...]"  打点数组（注意字段名**带空格**）：
   [{"position x":1.23,"position y":4.56,"scale":20.0,"index":0}, ...]
```

（③④ 的字段名来自 `slamremote/b/d.java`、`slamremote/b/c.java` 的 JsonReader 解析，逐个 nextName 比对过。）

**现在的代码**：

| 消息 | SlamService 的现状 | 后果 |
|---|---|---|
| `sync_data_size:N` | **完全没处理** → 落到 `log("DC ← …")` | 不回 `sync_data_size_success`，**机器人卡在第一步** |
| `sync_data_from_zenbo:{json}` | 没处理；`text.hasPrefix("iVBOR")` 永远 false（真串是 `sync_data_from_zenbo:` 开头） | 地图永远不显示 |
| `sync_scan_position_from_zenbo` | 没处理 | 打点同步不进来（只有本机 `scan()` 记的点） |
| `sync_data_size_success` | — | 我们作为客户端要发它 |

**修法**（都要加在 `handleDataText` 的 default 分支之前）：
1. `hasPrefix("sync_data_size:")` → 解析 N，`sendCommand("sync_data_size_success")`，按 N 初始化子图槽位
2. `hasPrefix("sync_data_from_zenbo:")` → 剥前缀、`JSONSerialization` 解析，按 `index` 落到槽位；`bitmap` 非空才 `decodeMap`
3. `hasPrefix("sync_scan_position_from_zenbo:")` → 解析数组，字段名**必须用带空格的 `"position x"` / `"position y"`**

⚠️ 附带一个旧疑点要复核：12-01 真机抓包时 `bitmap` **恒为 null**（机器人侧 `bitmap2Base64String` 抛 NPE）。
所以实现时必须**允许 bitmap 为空**——空就只画打点、不显示底图，不要因为解不开图就报错退出。

---

## A2. `SlamView` 里套了第二个 `NavigationStack`

`MoreTab.swift:15` 已经有 `NavigationStack`，`:63` 用 `NavigationLink { SlamView() }` 推开；
而 `SlamView.swift:24` 又写了一层 `NavigationStack { … }`。

→ **嵌套导航栈**。运行时表现：两层标题栏、`dismiss()` 行为不确定、`.navigationTitle("建图")` 落在内层。
不报编译错，但真机上看着就是错的。

**修法**：删掉 `SlamView` 里的 `NavigationStack { }`，把 `.toolbar { … }` / `.navigationTitle` /
`.alert` 直接挂在最外层 `VStack` 上。

---

## B. 中等：竞态与过时内容

| # | 问题 | 依据 | 建议 |
|---|---|---|---|
| B1 | `start()` 里的 `Task` 中途被 `stop()` 打断后会**覆盖状态**：`stop()` 置 `.idle` 后，那个 Task 仍会继续跑 `stage = .connecting`、`link.connect()` | `SlamService.swift:102-168`；`stop()` 只清属性不取消 Task | 存一个 `Task` 句柄，`stop()` 里 `task?.cancel()`；或在 Task 内每步前检查 `Task.isCancelled` |
| B2 | `SlamView` 顶部注释说"safebar 数据来自哪条消息还没查到、不画假的"——**已过时** | 2026-12-11 已查清：机器人 `isStartDetectDistance` + `current_distance`（见 `2026-12-11-建图链路与语音机制.md` 5.1） | 注释改成"数据源已确认，待实现" |
| B3 | `compassOn` 收到但 UI 完全没用；`charging` 只显示一个小图标 | `SlamService:279-288` | 按规格书补罗盘转盘/电量四档 |
| B4 | `mapImageBase64Bytes` 只写不读 | `SlamService:86/354` | 删掉或用来做日志 |
| B5 | `lastMessage` 有 `@Published` 但 View 没读 | `SlamService:65` | 可留可删 |

---

## C. 核对通过（这些不用再怀疑）

| 项 | 结论 |
|---|---|
| `HomecamMediaSession(strategy:useStun:)` | ✅ 存在（`HomecamMediaSession.swift:54`），`MediaStrategy` 是 struct，`static let slam` 在 `AppSettings.swift:114` |
| 6 个回调 `onSend/onLog/onVideoTrack/onDataChannelOpen/onStatus/onFailure` | ✅ 全部存在，类型匹配 |
| `startAsSlamClient(cusid:)` / `receive(_:)` / `sendCommand(_:)` / `close()` | ✅ 全部存在 |
| slam 相关内部成员 `isSlamMode` / `slamCusid` / `dataChannelLabel` | ✅ 都存在（`:89/95/97`） |
| `SlamLink.State` 的 4 个 case 与 `handleLinkState` 的 switch | ✅ 一致（`.idle/.connecting/.ready/.failed(String)`） |
| `NWEndpoint.Port(rawValue:)` | ✅ 已 `guard let`，**它确实返回可选**（上次 CI 就栽在这） |
| `NWConnection.stateUpdateHandler` 闭包显式标 `(NWConnection.State)` | ✅ 已标，推断链不会再断 |
| `connect(host:port: UInt16 = 9256)`，调用处传 `9256` | ✅ Int 字面量可隐式转 UInt16 |
| `RobotWebAPI(host:port:)` / `login(password:)` / `post(_:query:form:)` | ✅ 签名完全匹配（`Net/RobotWebAPI.swift:54/63/73`） |
| `RobotService.host:String` / `port:Int` / `password:String` | ✅ 类型匹配 `slam.start(host:port:password:)` |
| `SlamService()` 注入 | ✅ `ZenboHomecamApp.swift:11/19` 已 `environmentObject` |
| `SlamView` 入口 | ✅ `MoreTab.swift:63` |
| 部署目标 / 语言模式 | ✅ iOS **17.0** + Swift **5.0** → `.topBarLeading` 可用；跨 actor 访问非 Sendable 类只告警不报错 |
| `close()` 里 `[weak self]` 会不会因 `session = nil` 而失效 | ✅ **不会**：`onMain` 在主线程是**同步执行**（`:839-845`），`SlamService.stop()` 本身在主线程，close 已跑完才置 nil |
| `UIImage` 是否需要额外 `import UIKit` | ✅ `SlamView` 只 import SwiftUI 也能用（SwiftUI 在 iOS 上带来 UIKit）；`SlamService` 已显式 import |

---

## D. 必须真机才能定的

1. `bitmap` 到底会不会是 null（旧结论：恒 null）。
2. 机器人发 `sync_data_size:N` 的**时机**：是一开通道就发，还是要先发别的命令触发。
3. `scale_from_meter_to_pixel` 是否恒为 20（位姿 JSON 里带，但没见过别的值）。
4. 发送顺序：`slam_restore_enable` 之后，机器人是先回 `slam_first_connect` 还是先发 `sync_data_size`。
5. 建图的画面（视频）与打点抓帧的互斥时序（官方 `case 9` 里先关摄像头再抓关键帧）。

---

## 建议的修法顺序

1. **删 `NavigationStack` 嵌套**（5 行改动，纯 UI）
2. **补三段协议**（`sync_data_size` / `sync_data_from_zenbo` / `sync_scan_position_from_zenbo`，约 60 行）
3. 补任务取消（B1）
4. 之后再谈视觉复刻（照 `建图界面规格书-20261212.md` 重排）

> 前两项不补，真机一测就是"连上了、通道开了、但屏幕全黑没地图"——而这**不是链路问题**，
> 是客户端没回 `sync_data_size_success`。上次真机卡在这一步的概率很高。
