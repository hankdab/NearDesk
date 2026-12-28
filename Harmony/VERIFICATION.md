# 直板机离线验证记录

2026-12-28 在 Apple Silicon Mac 上完成离线验证。测试使用合成桌面、临时身份和事件记录器。未安装应用、采集真实桌面、注入真实输入或改变系统权限及原有配对。

## 结果

| 验证对象 | 实际结果 | 边界 |
| --- | --- | --- |
| Harmony 0.1.0 构建 1 | DevEco SDK 6.1.0.105 离线编译成功，含 ArkTS 字节码和 arm64 原生解码库，HAP 压缩完整性通过 | Debug 未签名，未安装。编译器有 26 条系统 API 异常处理提示，均在 Identity.ets，仍需真机检验各类系统失败 |
| 协议和直板机逻辑 | 18 项通过，0 失败 | Node 运行客户端 TypeScript 核心。10 组可用区域 × 3 种源画面，含横竖屏、窄屏、键盘缩小区域、中心及边角取整、黑边不落点。布局变化时旧拖动只释放一次，无旧坐标移动或额外点击 |
| 手机流程 | 6 组通过，0 失败 | Node 转译并运行实际非 UI 的 ArkTS 代码，用内存及系统接口替身检查发现、配对、重连、移除、握手中止、换网、退后台、重放及撤销。没有运行 ArkUI、鸿蒙系统安全存储或真实网络栈 |
| Swift NearDeskKit | 29 项通过，0 失败 | 含普通 iPhone 记录、扩展记录和错误身份拒绝。单独的 Apple 侧 1920×1080、60 帧目标合成回环发送、解码、回执各 240 帧。该数据不代表鸿蒙帧率 |
| Mac Host | 24 项通过，0 失败 | 使用测试身份、模拟权限和回环数据，覆盖锁屏清理、只读、直连、授权与撤销 |
| Apple 构建 | Mac 0.10.0、iOS 0.11.0 Debug 构建均成功 | 原 Xcode 工程的隔离副本，禁用签名，不覆盖在用程序。原 iPhone 未重装或重新配对 |
| 跨端协议回环 | TLS 1.3 双向认证、显示器选择、3 帧 H.264、逐帧回执、拖动、旋转、右键、滚动、中英文、退格和回车通过。错误及缺失的手机证书均被 Mac 拒绝。拒绝共享时无画面和输入，断开按住的鼠标时只有一次清理释放 | 使用 Swift Host、VideoToolbox、客户端共享协议核心与 Node TLS、FFmpeg 测试替身，仅 127.0.0.1。DNS-SD 记录通过进程管道传递，未在 LAN 广播。不是鸿蒙手机实测 |

## 如何核查

在仓库根目录执行以下命令，依赖和缓存要求见 [构建说明](README.md)。

```sh
bash Harmony/scripts/build.sh
bash Harmony/scripts/test.sh
unzip -t Harmony/entry/build/default/outputs/default/entry-default-unsigned.hap
unzip -p Harmony/entry/build/default/outputs/default/entry-default-unsigned.hap module.json
shasum -a 256 Harmony/entry/build/default/outputs/default/entry-default-unsigned.hap
```

本次未签名包 SHA-256 为 `cc975d7f914d52ac046d35cc682eff9965d5278cb1eb6feca17d9c26c62127e6`。仅用于核对当前产物，重新构建时文件时间等元数据可能改变摘要。读取包内 module.json 得到 `phone`、`minAPIVersion=60000020`、`targetAPIVersion=60100023`。仅声明 INTERNET 与 GET_NETWORK_INFO。包内有 `ets/modules.abc` 和 `libs/arm64-v8a/libneardesk.so`。

复测脚本运行 Swift 包测试、核心与平台替身测试及回环互通。Mac Host 独立套件使用 Xcode 的 NearDeskHost scheme → Test。Apple 两端的命令行构建分别选择 `platform=macOS,arch=arm64` 和 `generic/platform=iOS`，在已有本地缓存和锁文件的隔离工程使用 `-disableAutomaticPackageResolution -skipPackageUpdates -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO`。原始日志和未签名 HAP 仅留在本地。复测时可用 `bash Harmony/scripts/test.sh > validation.log 2>&1` 保存自己的输出。

## 待机主在场验证

没有可供本轮安装调试的已授权鸿蒙手机，尚未指定机型及系统版本。本次未签名、未安装，也未在鸿蒙模拟器进行视觉检查。

- [ ] 记录具体型号、系统构建号、API 等级和解码能力。先用包含兼容扩展的 Mac 与手机同网发现，确认双向 mDNS TXT 包能完整传递，取消后撤销请求。
- [ ] 验证 Asset Store 解锁、冷启动和移除后的身份行为。验证 NetworkKit 能载入 P-256 客户端私钥、接受为该连接指定的 Mac 临时证书，并返回匹配的证书、实际地址和 TLS 1.3。失败时保持拒绝，不关闭校验。
- [ ] 先共享合成测试画面。检查 H.264 同步解码、实际渲染、首帧回执、30/60 帧目标下的延迟、丢帧及温升。
- [ ] 真机竖屏、横屏、刘海或挖孔、系统导航栏、软键盘、候选词和旋转中拖动逐项确认。旧触点不可误点，下一次触摸按新布局定位。
- [ ] 机主明确允许后再验证实际屏幕只读、单屏选择、鼠标、输入、撤销、锁屏、退后台与断网。已有 iPhone 直连设置须保持独立。
