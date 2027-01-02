# NearDesk 支持 · Support

[提交问题 · Report an issue](https://github.com/hankdab/NearDesk/issues)　|　[隐私说明 · Privacy](https://github.com/hankdab/NearDesk/blob/main/PRIVACY.md)

## 首次连接

NearDesk Duo 和 NearDesk Host 需要在同一个可相互访问的私有 IPv4 子网内使用。最低系统要求为 iOS 17 和 macOS 15.2。iPhone Duo 的折叠适配需要 iOS 27.1 及以上。只想试试手势时，点手机上的「试用离线桌面」，无需连接 Mac。

1. 在 Mac 菜单栏点双屏图标，打开 NearDesk。只在可信网络开启「允许附近设备发现」。按系统提示允许本地网络访问。
2. 手机点选 Mac。首次配对时，请确认两端显示的两行指纹都一致。发现差异就取消。
3. 先收起私人窗口和通知。由 Mac 用户允许屏幕录制、选择只读或控制，再到手机选择一块屏幕。单屏默认直接进入。
4. 要输入，请先在 Mac 文档中点选正确位置，再点手机键盘。触控板用双指滚动或轻点右键，三指拖动。捏合桌面可缩放。

## 常见问题

**找不到电脑。** 确认 Mac 处于解锁状态且 NearDesk 菜单栏图标仍在。两端都需有本地网络访问许可。访客 Wi-Fi 可能隔离设备。检查后刷新手机上的「附近的 Mac」。每台 Mac 分别配对，切换前先断开。

**能看不能动。** 只读会话不能控制。Mac 用户需明确允许控制，且系统允许该版本发送事件。授权后回到 Mac 应用重新检查。无需开启输入监控。仍不成功时，先用空白文档测试，记录系统版本和权限提示文字。

**怎样使用手机麦克风？** 双方保存配对且正在控制真实桌面时，可在手机上执行「自检 · 不开麦」。两端核对 150/150 即表明合成传输完成。要测声音，先征得在场人员同意，再由本人选择「仅测电平」。初次同意麦克风许可后仍需主动开麦。可选转送需要 Mac 上已有兼容的 BlackHole 2ch。其他监听该设备的软件也可能取得声音。接收电平不能证明其他软件完成识别。

**如何停止？** 再点手机麦克风即可停止。关闭 Mac 窗口后应用仍在运行。请从菜单栏停止共享或退出。若要撤销今后的直连，在对应 Mac 上关闭该手机的直连控制，并在两端分别移除配对。

## 联系支持

通过 [GitHub Issues](https://github.com/hankdab/NearDesk/issues) 联系 NearDesk 维护者。点击「New issue」提交反馈，需要 GitHub 账号。所有人都可以查看反馈。请只提供应用版本、系统版本、设备类型、脱敏复现步骤与错误提示。不要发布桌面截图、语音、输入内容、配对码、指纹、证书、设备编号、网络地址或完整日志。

---

## Connect for the first time

Use NearDesk Duo on iPhone (iOS 17 or later) and NearDesk Host on Mac (macOS 15.2 or later) on the same reachable private IPv4 subnet. Fold-aware layouts on iPhone Duo require iOS 27.1 or later. The offline desktop on the iPhone lets you try gestures without a Mac.

1. Open NearDesk from the two-display icon in the Mac menu bar. Enable nearby discovery only on a trusted network. Allow local network access when prompted.
2. Choose the Mac on your phone. Confirm both fingerprint summaries match on both devices before pairing. Cancel if either differs.
3. Hide sensitive windows and notifications. The Mac user grants screen access and chooses viewing or control. Select one display on the phone. A single display opens directly by default.
4. Click a blank document before opening the phone keyboard. Scroll or right-click with two fingers on the trackpad, drag with three fingers and pinch the desktop to zoom.

## Troubleshooting

**The Mac is missing.** Check that the Mac is unlocked, the menu bar app is running and local network access is permitted on both devices. Guest Wi-Fi may isolate devices. Refresh nearby Macs. Pair each Mac separately and disconnect before switching.

**Viewing works but control does not.** The Mac user must allow control and macOS must allow this copy of the host to post events. After granting permission, recheck access in NearDesk Host. Input Monitoring is unnecessary. Try a blank document first.

**Voice input.** Both devices must remember the pairing and control of a live desktop must be active. Start with the microphone-free self-test. A count of 150/150 on both devices confirms synthetic transport. To check real audio, obtain consent from people nearby, then select level testing. Granting microphone permission alone does not start streaming. Optional forwarding requires a compatible BlackHole 2ch device already on the Mac. Other apps listening to it can receive the sound. The meter alone cannot establish downstream recognition.

**Stop sharing.** Tap the phone microphone again to stop audio. Closing the Mac window keeps the menu bar app running. Stop sharing or quit from the menu bar. To revoke future direct access, disable it for that phone on the Mac and remove the pairing on each device.

## Get help

Contact the NearDesk maintainer through [GitHub Issues](https://github.com/hankdab/NearDesk/issues). Select “New issue” and sign in to GitHub to post. All reports are public. Include only app and OS versions, device type, sanitized steps and the visible error. Never post desktop screenshots, audio, typed text, pairing codes, fingerprints, certificates, device identifiers, addresses or raw logs.
