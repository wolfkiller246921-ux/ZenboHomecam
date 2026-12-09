# ZenboHomecam

iPhone 上的 Zenbo 看家客户端。它连家里已经在跑的 **假云端**：登录、Socket.IO 通话信令，然后以主叫建立 WebRTC，收机器人画面，并在 DataChannel 上按住转头、行走。

安卓官方 `com.asus.robot.avatar`（补丁版）加这套假云端，仍然是手感金样。这只 App 对齐那条链路，不替代安卓。

## 这不是什么

- 不连 8765，没有 `/rtcoffer`、`/head`、`/drive`、cookie 登录，也不包一层 apitester 网页。
- 不复活公网华硕云。账号是假云端写死的本地身份。
- 不需要付费 Apple Developer Program。GitHub Actions 出未签名 IPA，AltStore 在手机上重签。

## Phase 1 做了什么

1. `POST https://<主机>:443/api/user/login`，再拉 `GET /api/user/listrobot`、`GET /api/user/<cusId>`、`POST /api/RtcUids/register`。
2. 用 **Engine.IO 3**（查询参数 `EIO=3`）连 `https://<主机>:443/socket.io/`。先尝试 WebSocket 升级（`2probe` / `3probe` / `5`），失败就退回长轮询。
3. 收到 Socket.IO 连接包 `40` 之后，发 `authentication`，等 `authenticated`（10 秒超时，和假云端注释里安卓的超时一致）。
4. 点「看家/呼叫」发 `call`，参数是 `[robotuid, room, extra字符串, null]`。`server.js` 把它收成 MQTT `gcm_action=rtc_phone_call` 推给机器人。
5. 处理 `receive_call_ready`、`answer_signal`、`answer_client_ready`、`hangup`。`receive_call_ready` 或 `answer_client_ready` 之后，本机作为主叫发 `offer`。`answer` 和 `candidate` 从 `send_msg_client` 收回来。

假云端入口是 Node `server.js` 的 443。REST 由它反代到 Python `mock_all.py` 的 8443。手机不要自己去连 8443 或 1887。

## 假账号（只在本地 mock 里有效）

| 名字 | 值 |
|---|---|
| CUSID / caller | `LOCAL-CUSID-0001` |
| 机器人 robotuid | `ZSERIAL001` |
| 用户 ticket | `LOCAL-TICKET-0001` |
| 机器人 ticket | `LOCAL-TICKET-ZROBOT-0001` |
| 手机 jwToken | `LOCAL-JWTOKEN` |
| 资料里的 uuid / 昵称 | `USER001` / `Admin` |

`mock_all.py` 的 `/api/user/login` **不读请求体**，任何 POST 都回上面这组身份。App 仍会 POST 表单 `email=a@b.com&cus_id=LOCAL-CUSID-0001`，方便在 `mock_all.log` 里认出是这只 iPhone。这不是华硕线上登录，没有生产密码。

后续请求带请求头 `Authorization: Ticket=<登录返回的 ticket>`。

## 协议假设（假云端不校验内容）

这些字段是按 `server.js` 的参数位和 `mock_all.py` 的注释定的，服务器收到什么都会回 `authenticated`：

- `authentication` 是**一个对象**：`ticket`、`cusId`、`cusid`（两个大小写都带上）、以及注册拿到的 `jwToken`。
- `call` 的第三个参数 `extra` **必须是 JSON 字符串**。服务器把它放进 MQTT，机器人用 `getString` 读。若传成对象，`extra` 会变成嵌套对象，机器人会解失败。
- 看家（默认）：`{"type":2,"video_call":false,"home_camera":true,"cusid":"...","robotuid":"...","nickname":"Admin","uuid":"USER001"}`。`mock_all.py` 写明 `video_call=false` 且 `home_camera=true` 会走 HomeCam，能弹出官方被叫界面。
- 视频电话：`video_call=true`、`home_camera=false`，走通讯录分支。机器人上已经插过 `LOCAL-CUSID-0001` 这个联系人时，安卓金样走的是这条。
- `server.js` 里 MQTT 的 `caller` 写死为 `LOCAL-CUSID-0001`，不看 App 传的 ticket。登录返回的 cusId 必须还是这个值。
- 挂断发 `hangup [robotuid, room]`。安卓有时发 `[null, null]`，服务器会退回这次通话记下的对端；这里直接带上机器人 id。
- 线格式已对过 socket.io 4 + `allowEIO3`：轮询包是 `<UTF-16长度>:<包>`，WebSocket 一帧一个包，事件形如 `42["call",...]`。App 启动时会跑一次同样的编解码自检。

## 手机怎么指到假云端

电脑上先开假云端（443 / 8443 / 1887，DNS 在 53）。当前电脑 IP 是 `192.168.1.240`。手机和电脑在同一个 Wi-Fi。

两条路，够一条就行：

1. **调试直连 IP（默认）。** 设置里主机填 `192.168.1.240`，域名覆盖留空。不用改手机 DNS。
2. **走域名。** 域名覆盖填 `rbrtcapi.asus.com`（或 `rbapi.asus.com`）。iPhone：设置 → 无线局域网 → 当前网络 → 配置 DNS → 手动，DNS 填 `192.168.1.240`。假云端会把 `*.asus.com` / `*.asus.com.cn` 指到这台电脑。

证书也是两条路：

- App 里打开「信任自签证书」（默认开）。URLSession 会接受这张自签证书。
- 或者关掉开关，把假云端 CA（`fakecloud-ca.crt`）装进 iPhone，再去 设置 → 通用 → 关于本机 → 证书信任设置，打开完全信任。

`Info.plist` 里的 `NSAllowsArbitraryLoads` 和 `NSAllowsLocalNetworking` 只是让 ATS 放行「可变 IP + 自签 HTTPS」。它不会自动信任证书，信任与否由上面的开关决定。主机是配置出来的，没法提前写死 `NSExceptionDomains`。

iOS 第一次访问局域网地址时，系统会问本地网络权限，需要允许。

## 怎么验收 Phase 1

安卓补丁版仍然是金样。先确认安卓还能看家（出画、转头、走路），再测这只 App。

1. 假云端开着。iPhone 装上这个 IPA（见下一节），打开「信任自签」，主机是 `192.168.1.240`。
2. 点「连接」。日志里应看到登录 `status:OK`、`listrobot` 的 `ZSERIAL001`、`sid=...`、然后 `← authenticated`。
3. 点「看家/呼叫」。电脑 `mock_all.log` 里应出现 `SIO <- call`，接着是桥接到 MQTT 的 `gcm_action=rtc_phone_call`，topic 是 `ZSERIAL001`。
4. 机器人弹出官方来电 / 进入可接听状态。App 日志接着出现 `receive_call_ready`，然后 `已发送 offer`，再收到 `answer`。大约 1.2 秒后出现 `answer_signal`（服务器代机器人补发的）。画面出现在上方，按住「转头」「行走」才动，松开就停。
5. 点「挂断」。日志里是 `hangup`，peer connection 关掉，机器人侧结束来电。

**不要同时开 8765 看家或 apitester 的 WebRTC。** 它和官方看家抢相机。8765 那套旧 IPA 继续当旁路，不要拿它的地址来填这里。

通话过程中把 App 留在前台。Phase 1 没有后台音频模式，进后台后系统可能挂起 Socket.IO。

## GitHub Actions 出 IPA

工作流：`.github/workflows/build-ipa.yml`。

- 触发：推到 `main`，或 Actions 页手动 Run workflow。
- 运行环境：`macos-15`，Xcode 16.x（优先 16.4，否则选 16 且小于 26 的最高版本）。
- 签名：`CODE_SIGNING_ALLOWED=NO`，同时关掉 `VALIDATE_PRODUCT`。不需要开发者账号，也不用在 Mac 上签名。
- 产物：Actions 的 artifact，名字是 `ZenboHomecam-unsigned.ipa`，保留 14 天。

安装：把这个 IPA 交给 AltStore / SideStore，用手机上的 Apple ID 重签后安装。Bundle id 是 `local.zenbohomecam.app`。

本仓库是独立的 `.xcodeproj`（Xcode 16 的同步目录工程），没有 Swift Package，也不克隆 ZenboRemote。

这台打包环境是 Linux，这里跑不了 `xcodebuild`。编译以 Actions 的未签名归档为准。

## 设置里每一项

| 项 | 默认 | 作用 |
|---|---|---|
| 主机 | `192.168.1.240` | 假云端电脑的 IP 或主机名 |
| 端口 | `443` | Node HTTPS。不要写成 8443 |
| 域名覆盖 | 空 | 非空时用这个名字发请求，DNS 必须指到假云端 |
| 信任自签证书 | 开 | 接受假云端自签证书 |
| 呼叫类型 | 看家 | 看家或视频电话，只影响 `extra` |
| 机器人 ID | `ZSERIAL001` | `call` 的第一个参数。`listrobot` 有结果时会写回 |

改完要重新点「连接」。

## 画面和遥控

`HomecamMediaSession` 在 `receive_call_ready` / `answer_client_ready` 之后建立 `RTCPeerConnection`，角色仍是主叫。offer 用 Plan B（`sdpSemantics = .planB`，WebRTC 137 里仍在，已标过时），本地流 id 是 `ARDAMS`，分组是 `audio video data`，音频 m 行在视频前面。数据通道标签是 `sdk_user`，id 为 1。房间名是 `type_home_cam`。不拆 `a=rtcp-mux`，也不走 8765。

信令 JSON 字符串的 `type` 为 `offer`、`answer`、`candidate` 或 `*_media_status`。candidate 同时带 `sdpMid` / `sdpMLineIndex` 和 `id` / `label`。挂断会关掉 peer connection。

转头和行走在 DataChannel 上按住发送、松开停止。指令表在 `DataChannelCommands.swift`。收到 `hc_heartbeat_message` 会回 `hc_heartbeat_response`。拍照和回充还没做按钮。

## Phase 3 指令（已接到按住控件）

指令表在 `ZenboHomecam/Signaling/DataChannelCommands.swift`，来自官方 DataChannel，不是 8765。

- 按下转头：`head_up_event_down` / `head_down_event_down` / `head_left_event_down` / `head_right_event_down`
- 松手：`head_event_up`
- 按下行走：`body_*_event_down`，外面包一层 `{"<事件名>":"<速度 JSON 字符串>"}`。速度表（慢/快）已经写在 `DataChannelCommands.Speed`。
- 松手：`body_event_up`
- 心跳：收到 `hc_heartbeat_message` 回 `hc_heartbeat_response`
- 之后再加 `TAKE_PICTURE`、`HEAD_RESET_POSITION`、`BACK_CHARGING_SEAT`、`BACK_CHARGING_CANCEL`

按住就发、松开就停。不要做成点一下走一步。这些行只写进 DataChannel，不要写进 Socket.IO。

## 源码地图

| 路径 | 内容 |
|---|---|
| `ZenboHomecam/Net/FakeCloudAPI.swift` | 登录、listrobot、用户资料、RtcUids |
| `ZenboHomecam/Net/EngineIO3Client.swift` | EIO3 客户端和编解码 |
| `ZenboHomecam/Signaling/CallSignaling.swift` | authentication / call / extra |
| `ZenboHomecam/Signaling/HomecamMediaSession.swift` | 主叫 WebRTC、画面、DataChannel |
| `ZenboHomecam/UI/HomeView.swift` | 状态、画面、转头、行走、挂断、日志 |
| `ZenboHomecam/Info.plist` | ATS 例外、本地网络说明 |
| `.github/workflows/build-ipa.yml` | 未签名 IPA |
