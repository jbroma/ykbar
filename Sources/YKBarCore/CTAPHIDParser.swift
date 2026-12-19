import Foundation

public struct FIDOChannelKey: Hashable, Sendable {
    public let deviceKey: String
    public let channel: UInt32

    public init(deviceKey: String, channel: UInt32) {
        self.deviceKey = deviceKey
        self.channel = channel
    }
}

public struct FIDOReportEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case touchNeeded
        case processing
        case completed
        case error(UInt8)
    }

    public let channel: UInt32
    public let kind: Kind

    public init(channel: UInt32, kind: Kind) {
        self.channel = channel
        self.kind = kind
    }
}

/// Parses CTAPHID 64-byte input reports sent by FIDO2/U2F security keys.
/// Reference: FIDO CTAP2 CTAPHID specification (KEEPALIVE = 0x3B, UPNEEDED = 0x02).
public enum CTAPHIDParser {
    public static let fidoUsagePage: Int = 0xF1D0
    public static let fidoUsage: Int = 0x01
    public static let yubicoVendorID: Int = 0x1050

    private static let initPacketMask: UInt8 = 0x80
    private static let cmdPing: UInt8 = 0x81
    private static let cmdInit: UInt8 = 0x86
    private static let cmdKeepalive: UInt8 = 0xBB
    private static let cmdError: UInt8 = 0xBF
    private static let broadcastChannel: UInt32 = 0xFFFF_FFFF

    private static let statusProcessing: UInt8 = 0x01
    private static let statusUPNeeded: UInt8 = 0x02

    public static func parse(_ report: UnsafeBufferPointer<UInt8>) -> FIDOReportEvent? {
        // Initialization packets carry 4-byte CID, 1-byte CMD (MSB=1), and 2-byte big-endian length.
        guard report.count >= 7, report[4] & initPacketMask != 0 else { return nil }

        let channel =
            (UInt32(report[0]) << 24)
            | (UInt32(report[1]) << 16)
            | (UInt32(report[2]) << 8)
            | UInt32(report[3])

        guard channel != 0, channel != broadcastChannel else { return nil }

        let cmd = report[4]
        switch cmd {
        case cmdKeepalive:
            guard report.count >= 8, report[5] == 0x00, report[6] == 0x01 else { return nil }
            switch report[7] {
            case statusUPNeeded:
                return FIDOReportEvent(channel: channel, kind: .touchNeeded)
            case statusProcessing:
                return FIDOReportEvent(channel: channel, kind: .processing)
            default:
                return nil
            }
        case cmdError:
            let code: UInt8 = report.count >= 8 ? report[7] : 0
            return FIDOReportEvent(channel: channel, kind: .error(code))
        case cmdInit, cmdPing:
            return FIDOReportEvent(channel: channel, kind: .processing)
        default:
            return FIDOReportEvent(channel: channel, kind: .completed)
        }
    }

    public static func parse(_ bytes: [UInt8]) -> FIDOReportEvent? {
        bytes.withUnsafeBufferPointer { parse($0) }
    }

    public static func parse(_ data: Data) -> FIDOReportEvent? {
        data.withUnsafeBytes { raw in
            parse(raw.bindMemory(to: UInt8.self))
        }
    }
}
