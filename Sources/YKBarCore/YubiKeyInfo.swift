import Foundation

/// YubiKey application capability bitmasks from Yubico's Management specification.
public struct YubiKeyCapability: OptionSet, Hashable, Codable, Sendable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    public static let otp = YubiKeyCapability(rawValue: 0x0001)
    public static let u2f = YubiKeyCapability(rawValue: 0x0002)
    public static let ccid = YubiKeyCapability(rawValue: 0x0004)
    public static let openpgp = YubiKeyCapability(rawValue: 0x0008)
    public static let piv = YubiKeyCapability(rawValue: 0x0010)
    public static let oath = YubiKeyCapability(rawValue: 0x0020)
    public static let hsmauth = YubiKeyCapability(rawValue: 0x0100)
    public static let fido2 = YubiKeyCapability(rawValue: 0x0200)

    /// Compact human-readable badges for enabled capabilities.
    public var displayLabels: [String] {
        var labels: [String] = []
        if contains(.fido2) {
            labels.append("FIDO2")
        } else if contains(.u2f) {
            labels.append("U2F")
        }
        if contains(.openpgp) { labels.append("OpenPGP") }
        if contains(.piv) { labels.append("PIV") }
        if contains(.oath) { labels.append("OATH") }
        if contains(.otp) { labels.append("OTP") }
        if contains(.hsmauth) { labels.append("HSM") }
        if labels.isEmpty, contains(.ccid) { labels.append("CCID") }
        return labels
    }

    public var hasCCID: Bool {
        !intersection([.ccid, .openpgp, .piv, .oath, .hsmauth]).isEmpty
    }

    public var hasFIDO: Bool {
        !intersection([.fido2, .u2f]).isEmpty
    }
}

public enum YubiKeyFormFactor: String, Hashable, Codable, Sendable {
    case usbAKeychain
    case usbANano
    case usbCKeychain
    case usbCNano
    case usbCLightning
    case usbABio
    case usbCBio
    case unknown

    public static func from(code: UInt8) -> YubiKeyFormFactor {
        switch code & 0x0F {
        case 0x01: .usbAKeychain
        case 0x02: .usbANano
        case 0x03: .usbCKeychain
        case 0x04: .usbCNano
        case 0x05: .usbCLightning
        case 0x06: .usbABio
        case 0x07: .usbCBio
        default: .unknown
        }
    }

    public var shortName: String {
        switch self {
        case .usbAKeychain: "USB-A"
        case .usbANano: "Nano (USB-A)"
        case .usbCKeychain: "5C"
        case .usbCNano: "5C Nano"
        case .usbCLightning: "5Ci"
        case .usbABio: "Bio (USB-A)"
        case .usbCBio: "Bio (USB-C)"
        case .unknown: "YubiKey"
        }
    }

    public var modelPrefix: String {
        switch self {
        case .usbAKeychain: "YubiKey 5"
        case .usbANano: "YubiKey 5 Nano"
        case .usbCKeychain: "YubiKey 5C"
        case .usbCNano: "YubiKey 5C Nano"
        case .usbCLightning: "YubiKey 5Ci"
        case .usbABio: "YubiKey Bio"
        case .usbCBio: "YubiKey C Bio"
        case .unknown: "YubiKey"
        }
    }

    public var symbolName: String {
        switch self {
        case .usbANano, .usbCNano: "cpu.fill"
        case .usbABio, .usbCBio: "touchid"
        default: "key.horizontal.fill"
        }
    }
}

public struct YubiKeyDeviceInfo: Equatable, Hashable, Sendable {
    public let serial: UInt32?
    public let firmwareVersion: String?
    public let formFactor: YubiKeyFormFactor
    public let isFIPS: Bool
    public let isSecurityKey: Bool
    public let usbSupported: YubiKeyCapability
    public let usbEnabled: YubiKeyCapability
    public let nfcSupported: YubiKeyCapability
    public let nfcEnabled: YubiKeyCapability
    public let isConfigLocked: Bool
    public let hasMoreData: Bool

    public init(
        serial: UInt32?,
        firmwareVersion: String?,
        formFactor: YubiKeyFormFactor,
        isFIPS: Bool,
        isSecurityKey: Bool,
        usbSupported: YubiKeyCapability,
        usbEnabled: YubiKeyCapability,
        nfcSupported: YubiKeyCapability = [],
        nfcEnabled: YubiKeyCapability = [],
        isConfigLocked: Bool = false,
        hasMoreData: Bool = false
    ) {
        self.serial = serial
        self.firmwareVersion = firmwareVersion
        self.formFactor = formFactor
        self.isFIPS = isFIPS
        self.isSecurityKey = isSecurityKey
        self.usbSupported = usbSupported
        self.usbEnabled = usbEnabled
        self.nfcSupported = nfcSupported
        self.nfcEnabled = nfcEnabled
        self.isConfigLocked = isConfigLocked
        self.hasMoreData = hasMoreData
    }

    public var hasNFC: Bool { !nfcSupported.isEmpty }
}

public enum YubiKeyManagementParser {
    /// Management application AID: A0 00 00 05 27 47 11 17
    public static let selectManagementAPDU: [UInt8] = [
        0x00, 0xA4, 0x04, 0x00, 0x08,
        0xA0, 0x00, 0x00, 0x05, 0x27, 0x47, 0x11, 0x17,
    ]

    public static func getDeviceInfoAPDU(page: UInt8 = 0) -> [UInt8] {
        [0x00, 0x1D, page, 0x00]
    }

    private static let tagUSBSupported: UInt8 = 0x01
    private static let tagSerial: UInt8 = 0x02
    private static let tagUSBEnabled: UInt8 = 0x03
    private static let tagFormFactor: UInt8 = 0x04
    private static let tagVersion: UInt8 = 0x05
    private static let tagConfigLocked: UInt8 = 0x0A
    private static let tagNFCSupported: UInt8 = 0x0D
    private static let tagNFCEnabled: UInt8 = 0x0E
    private static let tagMoreData: UInt8 = 0x10

    /// Parses one or more raw `GET_DEVICE_INFO` APDU responses (with or without trailing 0x90 0x00).
    public static func parse(pages: [[UInt8]]) -> YubiKeyDeviceInfo? {
        var tlvs: [UInt8: [UInt8]] = [:]
        var hasMoreData = false

        for raw in pages {
            guard !raw.isEmpty else { continue }
            var body = raw
            if body.count >= 2, body[body.count - 2] == 0x90, body[body.count - 1] == 0x00 {
                body.removeLast(2)
            }
            guard let declaredLength = body.first else { continue }
            let payload = Array(body.dropFirst())
            guard payload.count >= Int(declaredLength) else { return nil }

            let slice = Array(payload.prefix(Int(declaredLength)))
            guard let parsed = parseTLVs(slice) else { return nil }
            hasMoreData = parsed[tagMoreData] == [0x01]
            for (tag, value) in parsed where tag != tagMoreData {
                tlvs[tag] = value
            }
        }

        guard !tlvs.isEmpty else { return nil }

        let serial: UInt32? = tlvs[tagSerial].flatMap { bytes in
            guard bytes.count == 4 else { return nil }
            return (UInt32(bytes[0]) << 24)
                | (UInt32(bytes[1]) << 16)
                | (UInt32(bytes[2]) << 8)
                | UInt32(bytes[3])
        }

        let firmware: String? = tlvs[tagVersion].flatMap { bytes in
            guard bytes.count >= 3 else { return nil }
            return "\(bytes[0]).\(bytes[1]).\(bytes[2])"
        }

        let ffByte = tlvs[tagFormFactor]?.first ?? 0
        let formFactor = YubiKeyFormFactor.from(code: ffByte)
        let isFIPS = (ffByte & 0x80) != 0
        let isSecurityKey = (ffByte & 0x40) != 0

        let usbSupported = YubiKeyCapability(rawValue: readUInt16(tlvs[tagUSBSupported]))
        let usbEnabled = YubiKeyCapability(rawValue: readUInt16(tlvs[tagUSBEnabled]))
        let nfcSupported = YubiKeyCapability(rawValue: readUInt16(tlvs[tagNFCSupported]))
        let nfcEnabled = YubiKeyCapability(rawValue: readUInt16(tlvs[tagNFCEnabled]))
        let locked = tlvs[tagConfigLocked]?.first == 0x01

        return YubiKeyDeviceInfo(
            serial: serial,
            firmwareVersion: firmware,
            formFactor: formFactor,
            isFIPS: isFIPS,
            isSecurityKey: isSecurityKey,
            usbSupported: usbSupported,
            usbEnabled: usbEnabled,
            nfcSupported: nfcSupported,
            nfcEnabled: nfcEnabled,
            isConfigLocked: locked,
            hasMoreData: hasMoreData
        )
    }

    private static func parseTLVs(_ bytes: [UInt8]) -> [UInt8: [UInt8]]? {
        var result: [UInt8: [UInt8]] = [:]
        var index = 0
        while index < bytes.count {
            let tag = bytes[index]
            index += 1
            guard index < bytes.count else { return nil }
            let length = Int(bytes[index])
            index += 1
            guard index + length <= bytes.count else { return nil }
            result[tag] = Array(bytes[index..<(index + length)])
            index += length
        }
        return result
    }

    private static func readUInt16(_ bytes: [UInt8]?) -> UInt16 {
        guard let bytes, !bytes.isEmpty else { return 0 }
        if bytes.count == 1 { return UInt16(bytes[0]) }
        return (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
    }

    /// Decodes a USB `bcdDevice` integer (e.g. `0x0580`) to a firmware version (`"5.8.0"`).
    public static func firmwareFromBCD(_ bcd: Int) -> String? {
        guard bcd > 0 else { return nil }
        let major = (bcd >> 8) & 0xFF
        let minor = (bcd >> 4) & 0x0F
        let patch = bcd & 0x0F
        return "\(major).\(minor).\(patch)"
    }

    /// Infers coarse USB capabilities from a Yubico USB Product ID when CCID metadata is unavailable.
    public static func capabilitiesFromProductID(_ pid: Int) -> YubiKeyCapability {
        switch pid {
        case 0x0120, 0x0121: return [.u2f, .fido2]
        case 0x0401: return [.otp]
        case 0x0402: return [.u2f, .fido2]
        case 0x0403: return [.otp, .u2f, .fido2]
        case 0x0404: return [.ccid]
        case 0x0405: return [.otp, .ccid]
        case 0x0406: return [.u2f, .fido2, .ccid]
        case 0x0407: return [.otp, .u2f, .fido2, .ccid]
        default: return []
        }
    }
}

public struct ConnectedYubiKey: Identifiable, Hashable, Sendable {
    public let id: String
    public let deviceKey: String?
    public let locationID: Int?
    public let slotName: String?
    public let productName: String
    public let productID: Int?
    public let serial: UInt32?
    public let firmwareVersion: String?
    public let formFactor: YubiKeyFormFactor
    public let isFIPS: Bool
    public let isSecurityKey: Bool
    public let enabledCapabilities: YubiKeyCapability
    public let hasNFC: Bool

    public init(
        id: String,
        deviceKey: String? = nil,
        locationID: Int? = nil,
        slotName: String? = nil,
        productName: String,
        productID: Int? = nil,
        serial: UInt32? = nil,
        firmwareVersion: String? = nil,
        formFactor: YubiKeyFormFactor = .unknown,
        isFIPS: Bool = false,
        isSecurityKey: Bool = false,
        enabledCapabilities: YubiKeyCapability = [],
        hasNFC: Bool = false
    ) {
        self.id = id
        self.deviceKey = deviceKey
        self.locationID = locationID
        self.slotName = slotName
        self.productName = productName
        self.productID = productID
        self.serial = serial
        self.firmwareVersion = firmwareVersion
        self.formFactor = formFactor
        self.isFIPS = isFIPS
        self.isSecurityKey = isSecurityKey
        self.enabledCapabilities = enabledCapabilities
        self.hasNFC = hasNFC
    }

    public var serialString: String? {
        serial.map(String.init)
    }

    public var nicknameKey: String {
        serialString ?? id
    }

    public var displayModel: String {
        var name: String
        if isSecurityKey {
            name = formFactor == .usbCKeychain ? "Security Key C" : "Security Key"
        } else if formFactor != .unknown {
            name = formFactor.modelPrefix
        } else {
            name = productName
        }
        if hasNFC, !name.contains("NFC"), formFactor == .usbAKeychain || formFactor == .usbCKeychain {
            name += " NFC"
        }
        if isFIPS, !name.contains("FIPS") {
            name += " FIPS"
        }
        return name
    }

    public func resolvedNickname(in nicknames: [String: String]) -> String? {
        if let exact = nicknames[nicknameKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !exact.isEmpty
        {
            return exact
        }
        if let serial = serialString, serial.count >= 4 {
            let suffix = String(serial.suffix(4))
            if let bySuffix = nicknames[suffix]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !bySuffix.isEmpty
            {
                return bySuffix
            }
        }
        return nil
    }

    public func displayName(nicknames: [String: String]) -> String {
        resolvedNickname(in: nicknames) ?? displayModel
    }

    public func merging(management info: YubiKeyDeviceInfo, slotName: String?) -> ConnectedYubiKey {
        let mergedSerial = info.serial ?? serial
        let mergedID = mergedSerial.map(String.init) ?? id
        return ConnectedYubiKey(
            id: mergedID,
            deviceKey: deviceKey,
            locationID: locationID,
            slotName: slotName ?? self.slotName,
            productName: productName,
            productID: productID,
            serial: mergedSerial,
            firmwareVersion: info.firmwareVersion ?? firmwareVersion,
            formFactor: info.formFactor != .unknown ? info.formFactor : formFactor,
            isFIPS: info.isFIPS || isFIPS,
            isSecurityKey: info.isSecurityKey || isSecurityKey,
            enabledCapabilities: info.usbEnabled.isEmpty ? enabledCapabilities : info.usbEnabled,
            hasNFC: info.hasNFC || hasNFC
        )
    }
}
