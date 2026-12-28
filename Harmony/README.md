# NearDesk 鸿蒙直板机预览版

**0.1.0 为源码预览版，已完成本地编译与离线测试，尚未用鸿蒙真机或系统网络栈完成联调。** 仓库提供客户端、Mac 兼容扩展、测试和构建脚本。未签名的调试 HAP 可在本地构建。Apple 端版本号保持为 iPhone 0.11.0 和 Mac 0.10.0。

## 适用范围

| 项目 | 本阶段目标 |
| --- | --- |
| 系统 | 原生 HarmonyOS 6.0.0–6.1.0，API 20–23。工程最低 API 20，编译及目标 API 23 |
| 手机 | `phone`，`arm64-v8a`，直板手机单窗口。需要 Wi-Fi、可用的 mDNS、双向 TLS 1.3、受保护的本机存储，以及能以同步模式输出到 Surface 的 H.264 解码器 |
| 网络 | 手机与 Mac 在同一受信任私有 IPv4 子网，手机使用 Wi-Fi，Mac 可接以太网。需允许局域网发现及两端直接通信 |
| 范围外 | HarmonyOS 4.x、5.x、Android APK、平板、穿戴和折叠屏专用布局。未对 API 24 及更高版本或任何具体型号作兼容承诺 |

未提供具体机型。本阶段未验证任何鸿蒙实机型号。系统版本、硬件解码能力和设备网络策略都可能影响实际运行。纯 IPv6、蜂窝、VPN、访客网络客户端隔离和跨网段使用不在验证范围内。

## 从源码构建

在 NearDesk 仓库根目录执行。使用已安装的 DevEco Studio、HarmonyOS 6.1.0 SDK、Native SDK 和随附 Node、JBR、Hvigor。本机编译环境为 macOS arm64，SDK 6.1.0.105，Hvigor OHOS 插件 6.23.5。脚本检查本地工具，只在工程内建立指向现有工具和本地 C++ 类型声明的链接，保留 `--offline`，不调用包管理器或安装器。

```sh
bash Harmony/scripts/build.sh
unzip -t Harmony/entry/build/default/outputs/default/entry-default-unsigned.hap
```

默认 DevEco 路径为 `/Applications/DevEco-Studio.app/Contents`。其他位置可先设置 `DEVECO_HOME` 指向实际的 Contents 目录。源码也可用 DevEco Studio 打开 `Harmony/`。本阶段无签名配置，**该 HAP 不能直接安装使用**。后续真机调试须由机主在 DevEco Studio 选择本人的开发签名、匹配的包名和已授权设备，再构建签名的调试包。不要把签名材料提交至代码仓库。

**Mac 端需要包含本次兼容扩展的源码构建。** 请使用同一份源码的 `NearDesk.xcodeproj`，选择 `NearDeskHost` 和 My Mac。现用旧版可能会出现在设备列表，但会忽略带扩展的请求，不能单靠安装手机端连接。不要同时启动两个 Host。正式切换前应沿用原 Mac 签名身份、Bundle ID、钥匙串访问和应用路径，避免影响此前的 iPhone 配对或系统授权。本次只在隔离目录进行了禁用签名的构建，未替换在用应用。iOS 无需重新安装。Apple 端依赖见 `Kit/Package.resolved`，离线构建需要已有缓存。

## 首次使用与验收顺序

1. 在 Mac 菜单栏打开 NearDesk，启用「允许同一局域网的 NearDesk 发现我」。测试时建议先选 30 帧，避免把解码能力和配对问题混在一起。
2. 手机点「查找附近的 Mac」，选择目标。首次连接时逐字核对两端显示的 Mac 和手机两组完整指纹。先点手机「两组都一致，继续配对」，再点 Mac「一致，确认配对」。不一致应取消。操作超时后重新点选，不复用旧票据。
3. 在 Mac 点「共享测试画面」，先确认合成桌面可见。没有控制许可只会显示只读。测试通过再收起敏感窗口和通知，分别验证「允许手机选屏 · 只读」及「允许手机选屏并控制」。屏幕录制和发送事件的系统授权由机主在 Mac 上决定。
4. 从手机选一块屏幕。看到「可控制」后，单指点按或拖动，双指上下滚动或轻点右键。点「键盘」，用手机输入法选好文字再点「发送」，每次至多 20 个 UTF-16 单元。退格、回车是独立按键。输入发送到 Mac 当前焦点，请先确认目标输入框。
5. 旋转手机或展开键盘时，画面按剩余区域等比缩放。比例不同会有留白，留白不响应输入。拖动期间改变布局会结束旧拖动，抬指后重新触摸。应用退到后台会断开，回到前台需主动重连。
6. 手机在校验通过且收到首帧渲染回执后保存配对，最多 15 台 Mac。Mac 是否保存设备和是否开启直连分别由 Mac 决定。手机「移除」只删除本地信任。要撤销 Mac 授权，请在 Mac 关闭该设备的「直连控制」或移除该手机。原有 iPhone 的授权不授予新设备。

## 为什么 Mac 需要兼容扩展

- 现有 Mac 在 `_neardesk._udp` 发布可用记录。手机点选后通过 `_nd-request._udp` 发布带随机 UUID、90 秒截止时间和手机公钥指纹的请求。发现信息在局域网可见，不包含私钥，不作为可信身份。
- 现有双向 TLS 使用每次轮换的自签证书。鸿蒙客户端在连接前需要显式的信任锚。仅带 `x=leaf1` 的请求会触发兼容回应，Mac 使用原密钥签发包含本机私有地址的短期叶证书，在本次 ready TXT 的 `c0…` 中传送公开 DER 的 Base64 分段。原 iOS 的发现、请求和回应字段保持原样。无新常驻端口。
- 手机核对请求 ID、随机票据、时限、地址、端口和完整指纹。校验证书精确用途、名称、IP、有效期、自签名和 P-256 公钥指纹后，才作为本连接的锚。系统证书检查保持开启，限定 TLS 1.3，携带手机证书。握手后再核验对端实际证书、协商版本和地址，成功前不发送应用请求。系统若不接受该临时叶证书，连接失败，不回退到明文或关闭校验。
- 设备密钥和本机绑定的信任列表使用 Asset Store，仅设备解锁时可用，不同步。为系统 TLS 客户端提供私钥时会在进程内临时生成 PKCS#8 / PEM，未写入普通文件。存储不可读或已有信任而密钥缺失时停止配对。
- 信令和视频沿用五字节包头、Swift Codable JSON 与 H.264 AVCC。系统解码器接收转换后的 Annex B。按顺序提交渲染成功后才发送 displayed。首帧和有效会话授权均具备时才发送控制。Mac 保留独立选屏、授权、撤销和输入清理。

## 离线复测

```sh
bash Harmony/scripts/test.sh
```

脚本使用现有 Xcode、Swift 缓存、Node、TypeScript、FFmpeg 和 DevEco 随附的 TypeScript。缺少缓存将停止，脚本不下载依赖。Swift 测试中的 Bonjour 仅本机可见，跨端测试仅连接 127.0.0.1，全部使用临时身份、合成画面和事件记录器。手机页面的系统接口替身测试不启动设备，不运行 ArkUI 画面。结果和真机清单见 [验证记录](VERIFICATION.md)。

## 源码导航与官方依据

- [入口和界面](entry/src/main/ets/pages/Index.ets) · [协议与手势](entry/src/main/ets/core/) · [鸿蒙系统接口](entry/src/main/ets/platform/) · [原生解码器](entry/src/main/cpp/decoder.cpp)
- [Mac 发现协议](../Kit/Sources/NearDeskKit/Nearby.swift) · [原身份签发证书](../Kit/Sources/NearDeskKit/Pairing.swift) · [Mac 会话](../Host/Models/HostModel.swift)
- 华为 [6.1.0 SDK 版本说明](https://developer.huawei.com/consumer/cn/doc/harmonyos-releases/overview-610/) 与 [视频解码接口](https://developer.huawei.com/consumer/cn/doc/harmonyOS-references/capi-native-avcodec-videodecoder-h/) 说明了版本与能力。同步查询输入、输出缓冲区需要 API 20，因而最低目标选为 6.0.0。
- 华为 [mDNS](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-net-mdns/) · [TLS Socket](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-socket/) · [X.509 证书](https://developer.huawei.com/consumer/cn/doc/harmonyOS-references/js-apis-cert/) · [ECC 密钥转换](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/crypto-convert-binary-data-to-asym-key-pair/) · [安全存储](https://developer.huawei.com/consumer/en/doc/harmonyOS-guides/asset-js-add/)
