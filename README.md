<p align="center"><img src="Phone/Assets.xcassets/AppIcon.appiconset/NearDesk-1024@1x.png" alt="NearDesk" width="96"></p>

# NearDesk

**在手机上查看和操作 Mac，按需发送手机语音。** NearDesk 通过私有局域网发现、配对和传输画面，无需注册账号或搭建中继服务器。iPhone Duo 支持双屏触控板和笔记本模式。[鸿蒙直板机客户端](Harmony/README.md) 已提供源码预览，仍待真机验证。

Native remote desktop for iPhone Duo and Mac, with a [HarmonyOS phone preview](Harmony/README.md). Discover a nearby Mac over Bonjour, pair locally, choose one display and control it with gestures and the phone keyboard. The HarmonyOS client has passed offline tests and awaits device validation.

[MITNC-1.0 许可](LICENSE) · [快速上手](#快速上手) · [构建](#从源码构建) · [测试](#运行测试) · [安全说明](#连接与权限)

| 发现 Mac | 在手机上选屏 |
| --- | --- |
| ![Duo 模拟器的附近设备界面](Docs/Guide/Home.png) | ![Duo 模拟器的显示器选择界面](Docs/Guide/Displays.png) |

*上图为此前 Duo 模拟器的合成示例，0.12.0 的首页已调整。*

## NearDesk 1.0 · iPhone 构建 13，Mac 构建 14

[Mac 源码](https://github.com/hankdab/NearDesk/releases/tag/mac-v1.0.0) · [iPhone / Duo 源码](https://github.com/hankdab/NearDesk/releases/tag/ios-v1.0.0) · [支持](SUPPORT.md)

两个标签对应同一工程。下载任一源码包即可在 Xcode 中分别构建两端。Mac 端启用 App Sandbox，并按系统版本提示如何授权发送输入事件。只读观看无需控制权限。请在不含私人信息的窗口中先验证操作，确认撤销控制后鼠标与键盘停止响应远程输入。

iPhone 可保存多台 Mac 并设置本机备注。控制期间，手机可按次主动发送语音或执行不开麦的自检。Mac 仍可撤销控制和随时断开。此版本提供源码供自行构建，遵循仓库自定义许可证。没有随源码分发签名、通用安装包或音频驱动。

- [使用指南、排查和真机验收](VOICE.md)
- [隐私说明](PRIVACY.md) · [第三方声明](About/Notices.txt)

## 鸿蒙直板机预览版

[鸿蒙客户端、构建与使用说明](Harmony/README.md) · [离线验证与真机待测项](Harmony/VERIFICATION.md)

目标为原生 HarmonyOS 6.0–6.1（API 20–23）的 arm64 直板手机。当前已编译未签名 HAP 并完成离线协议验证，未在鸿蒙真机上验证。连接需要包含本次兼容扩展的 Mac 源码构建。以下 Duo 指南和性能记录仅适用于 Apple 端。

## 快速上手

1. 在信任的局域网连接两端。Mac 可使用有线网络，手机需要能直接访问该 Mac 所在的私有 IPv4 子网。
2. 启动 `NearDeskHost`。菜单栏出现双屏图标，程序坞不显示图标。点击「打开 NearDesk…」，在 Mac 上允许局域网发现。按系统提示确认屏幕录制权限，控制鼠标和键盘还需要发送事件权限。
3. 在 iPhone 首页选择要连接的 Mac。首次连接核对双方显示的**两行指纹摘要**，两行都一致才点「一致，配对」。完整公钥指纹由两端在 TLS 握手中校验。可先共享测试画面，或在 Mac 允许手机选屏和只读观看。
4. 在手机选择一块显示器。只有一块屏幕时默认直接进入，可在手机首页关闭这个选项。共享前请先收起敏感内容和通知。
5. 需要免重复确认时，在 Mac 为已核实的手机打开「直连控制」。后续连接仍会认证设备身份。关闭直连或移除该设备可撤销许可。

**关掉 Mac 主窗口会继续共享。** 在菜单栏选「停止共享并断开本次」可断开本次连接。选「退出 NearDesk」可完全停止服务。锁屏、睡眠、退出登录或连接中断也会结束会话。未设置登录自动启动。

### 多台 Mac 和语音

- 每台 Mac 单独配对和授权。收到首帧后保存，点「我的 Mac」旁的设备菜单修改备注名或移除。备注仅存于这部手机。切换电脑需要先断开，重新选择目标。只移除手机端记录不会撤销另一端的直连许可。
- 语音要求双方都保存了配对，且正在控制真实桌面。点手机麦克风选择「自检 · 不开麦」「开麦 · 仅测电平」或「开麦 · 转送 BlackHole 2ch」。开麦前先征得在场者同意。首次 iOS 授权后还需主动选择一次，Mac 不重复弹出语音确认。
- 再点手机麦克风或在 Mac 菜单栏停止。失去控制、断线、手机失去前台或音频中断会停麦，重连默认关闭。BlackHole 仅用于可选转送。系统输入、输出与提示音均不会自动改变。

## 手势和输入法

| 区域 | 手势 | 功能 |
| --- | --- | --- |
| 桌面 | 单指点按或拖动 | 定位、左键或拖动 |
| 桌面 | 双指捏合 | 最高 4 倍，放大后双指平移，点倍率复位 |
| 触控板 | 单指移动或轻点 | 移动光标或单击 |
| 触控板 | 双指上下滑或轻点 | 滚动或右键 |
| 触控板 | 三指拖动 | 拖动窗口，抬指即松开 |
| 控制栏 | 键盘图标 | 调用手机输入法，支持中文、英文、退格和回车 |

输入前先在 Mac 画面点选目标文本框。拼音选词期间，尚未确认的文字留在手机。**已确认的内容发送到 Mac 当前拥有键盘焦点的窗口**，这个窗口可能位于另一块屏幕上。回车的行为由目标软件决定。未实现剪贴板同步、任意快捷键或文件传输。个别应用会自行解释键码，可能忽略 Unicode 文本。

![合成图案和独立触控板](Docs/Guide/Controls.png)

### iPhone Duo 笔记本模式

把 Duo 的下半边平放在桌面，**折痕横着，打开到大于 90°、小于 180°**。在可控制的会话中，上屏完整显示 Mac 桌面，下屏自动变成触控板。无需在 Mac 上切换模式。

<p align="center"><img src="Docs/Guide/Laptop.png" alt="模拟横向折痕，上半屏是合成桌面，下半屏是触控板与键盘按钮" width="340"></p>

*Duo 模拟器的离线示例，横向折痕和 120° 角度由测试参数提供。*

- **打字**　先选中 Mac 的输入框，再点下屏「键盘」。手机输入法会占用下屏空间，点收起按钮即可恢复触控板。接了外接键盘时，空间足够就能同时使用触控板。
- **切换姿态**　折痕竖着时仍可左右交换书本式布局。放平后恢复普通布局。处在 90°、180° 或无法读取角度时，按系统提供的可用分区布局。切换布局会释放当前拖动，抬指后再触摸即可继续。
- **试用**　首页点「试用离线桌面」，可以在合成便签上试打字。演示内容仅保存在当前页面内。真实会话只读时无法发送文字或鼠标操作。

分区依据 SwiftUI 的 [DeviceHinge](https://developer.apple.com/documentation/swiftui/devicehinge) 和系统报告的折痕位置。角度更新精度由系统决定。

## 从源码构建

需要 Apple Silicon Mac、完整 Xcode 和对应 SDK。iPhone 和 Mac 1.0 使用 Xcode 27.2 构建，部署目标为 macOS 15.2 和 iOS 17.0。折叠布局 API 需要 iOS 27.1 或更新 SDK。已有共享的 Xcode 工程与 scheme。首次构建需解析 Swift Package 依赖。

```sh
git clone --branch mac-v1.0.0 --single-branch https://github.com/hankdab/NearDesk.git
cd NearDesk
open NearDesk.xcodeproj
```

- **Mac** 选择 `NearDeskHost` 和「My Mac」。日常使用建议采用固定身份签名，并从固定路径启动，便于 macOS 识别已授予的权限。
- **iPhone** 选择 `NearDesk` 和自己的设备，在 Signing & Capabilities 中选择自己的开发团队，按需配置唯一的 Bundle Identifier 后运行。项目没有附带开发证书、设备描述文件或签名安装包。
- 只想看看布局时，在装有 Duo 模拟器的 Mac 上执行 `make duo`，点「试用离线桌面」。如修改了 `project.yml` 或新增源文件，用 XcodeGen 的 `xcodegen generate` 重新生成项目。
- 仓库中的命令行检查按默认 Bundle Identifier 执行。自定义标识时，也要同步更新相应的构建校验、钥匙串服务和诊断工具配置。

### Mac 归档说明

构建 14 的版本号已写入 Host 目标。需要复现其 Xcode 归档配置时，可在 Mac 的 `xcodebuild archive` 命令中加入 `-xcconfig ResourceSigning.xcconfig`。此配置只针对 swift-crypto 5.4.0 的四个无可执行代码资源包，让外层应用签名保护其中的隐私清单。正常调试无需指定它。更新依赖前请重新检查这些包的内容。应用本身仍需使用自己的签名。

## 运行测试

```sh
make test           # 纯合成手势、布局、拖动清理和 VideoToolbox 编解码
make test-voice     # 纯内存合成语音、20 ms 分帧、重采样与停止清理
make test-kit       # 设备身份、配对、双向 TLS、授权和 H.264 回环
make test-mac       # Mac 窗口、菜单栏生命周期、控制和撤销
make test-keyboard  # Duo 模拟器原生输入框与拼音组合状态
make test-ui        # 从手机首页进入，合成桌面与输入记录器
make test-stream    # 独立 Mac 进程到 Duo 模拟器
make release-check  # 两端 Release 构建和测试凭据排除检查
```

键盘、界面和独立串流测试使用项目专用的 `NearDesk Duo QA` 模拟器。可选的 `make test-duration` 会用约 31 分钟验证长会话。历史实验 `make lab` 仅用于本机回环调试，其短时测试证书和固定测试口令不能用于实际连接。

1.0 的检查范围与历史结果见 [验证范围](VOICE.md#验证范围)。合成回环通过不能推断真实局域网断线率、音质、录音权限、转送或识别结果。

### 历史版本记录

iPhone 0.11.0 在 Xcode 27.2 上通过 22 组离线检查、6 项输入法测试和 5 项界面测试。独立 Mac 进程到 Duo 模拟器的 H.264 合成回环解码 350 帧，平均 59.50 帧/秒。两端 Release 构建通过。

笔记本模式的自动化测试从首页进入，使用模拟的 120° 横向折痕，验证触控板、离线便签、合成画面、回环输入和撤销控制。可在 iOS 模拟器 Debug 方案添加启动参数 `-loopback-ui -laptop-preview`，然后点「试用离线桌面」。该参数不会进入真机 Release。真实铰链响应及不同输入法在折叠真机上的占位仍需实测。

0.10.0 已在真机局域网中验证配对直连、手机选屏、控制、手势、中文输入和 Mac 关窗后继续使用。模拟器和合成回环单独验证错误身份、失效授权和拖动清理。视频提供 30 或 60 帧/秒的目标值，实际帧率取决于画面变化、设备和网络。

## 连接与权限

- Bonjour 服务 `_neardesk._udp` 与 `_nd-request._udp` 只用于发现。网络上的其他设备可以观察到发现信息。只在可信网络中开启发现。
- Network.framework 使用双向 TLS 1.3，按完整公钥指纹核对双方身份，检查证书签名、用途和有效期。保存设备时，身份私钥留在系统钥匙串。配对与直连许可分开管理。
- ScreenCaptureKit 采集单块选定显示器，VideoToolbox 编解码 H.264。允许屏幕录制的系统权限范围比一次选屏更广。应用在选屏后才开始采集，不保存桌面。Mac 不录制麦克风或系统声音。可选语音由 iPhone 主动开启，经同一条双向认证的连接发给对应 Mac。
- 收到首帧回执且本次控制授权有效后才能输入。只读状态不能发送鼠标和文字操作。撤权、锁屏、断开后旧控制令牌失效。
- 项目不包含公网访问、云中继或绕过系统授权的功能。需要停用时，在菜单栏退出，并可在系统设置中撤销授权。

## 项目结构

| 路径 | 内容 |
| --- | --- |
| `Harmony/` | 鸿蒙直板机客户端、离线测试与构建说明 |
| `About/` | 两端共用的离线帮助与许可文本 |
| `Host/` | 菜单栏、选屏、权限检查、本地事件与可选语音输出 |
| `Phone/` | 发现、设备管理、显示、折叠适配、系统键盘与麦克风 |
| `Kit/` | 配对、传输、会话、编解码与协议测试 |
| `Shared/` | 视口、手势和合成桌面 |
| `HostTests/`、`KeyboardTests/`、`UITests/` | Mac 和 Duo 的端到端验证 |
| `Lab/`、`Mac/`、`Tests/` | 离线验证、回环工具和早期实验 |

## 许可与致谢

本项目源码按 [MIT + NO CLAUDE License（MITNC-1.0）](LICENSE) 提供，标识为 `LicenseRef-MITNC-1.0`。这是一份带有特定排除条款的自定义许可证。使用和再分发前请阅读完整条款，特别是第 2 节。第三方依赖保留各自许可。

证书处理采用 Apple 的 [Swift Certificates](https://github.com/apple/swift-certificates)，另有 [Swift ASN.1](https://github.com/apple/swift-asn1) 与 [Swift Crypto](https://github.com/apple/swift-crypto) 作为传递依赖。设计上参考了 [Sill](https://github.com/Saffsanity/sill)、[Duo Workspace](https://github.com/kesku/duo-workspace)、[Duo Desktop](https://github.com/Stratechery/duo-desktop) 和 [Local Desktop](https://github.com/parasetam0l/local-desktop) 的相关思路。NearDesk 使用自己的协商和串流协议。
