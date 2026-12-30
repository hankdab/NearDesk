import Foundation

public enum DeskError: LocalizedError {
    case identity, storage, invitation, network, transport, timeout, protocolViolation, codec, closed
    public var errorDescription: String? {
        switch self {
        case .identity: return "设备身份已变化，请检查两端身份，再重新配对。"
        case .storage: return "无法访问这台设备的钥匙串。请解锁设备，或选择仅连接本次。"
        case .invitation: return "邀请无效、已过期，或不属于这台 iPhone，请重新配对。"
        case .network: return "请将两端连接至同一私有 IPv4 子网，并允许本地网络访问。"
        case .transport: return "无法建立安全连接。请检查网络、邀请和本地网络权限。"
        case .timeout: return "等待超时，连接已关闭。"
        case .protocolViolation: return "收到不符合当前会话规则的数据，已断开。"
        case .codec: return "无法处理视频帧，已停止共享。"
        case .closed: return "对方已断开。"
        }
    }
}
