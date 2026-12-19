import Testing
@testable import YKBarCore

@Suite("YubiKeyInfo")
struct YubiKeyInfoTests {
    @Test func parsesYubiKey5CNanoTLV() {
        // Synthetic GET_DEVICE_INFO payload for a YubiKey 5C Nano (serial 12345678, fw 5.8.0).
        let page0: [UInt8] = [
            0x33,
            0x01, 0x02, 0x17, 0x3F,
            0x03, 0x02, 0x17, 0x3E,
            0x02, 0x04, 0x00, 0xBC, 0x61, 0x4E,
            0x04, 0x01, 0x04,
            0x05, 0x03, 0x05, 0x08, 0x00,
            0x06, 0x02, 0x00, 0x00,
            0x07, 0x01, 0x0F,
            0x08, 0x01, 0x00,
            0x0A, 0x01, 0x00,
            0x0F, 0x01, 0x00,
            0x20, 0x03, 0x00, 0x00, 0x00,
            0x21, 0x03, 0x00, 0x00, 0x00,
            0x10, 0x01, 0x01,
            0x90, 0x00,
        ]

        let info = YubiKeyManagementParser.parse(pages: [page0])
        #expect(info != nil)
        #expect(info?.serial == 12_345_678)
        #expect(info?.firmwareVersion == "5.8.0")
        #expect(info?.formFactor == .usbCNano)
        #expect(info?.isFIPS == false)
        #expect(info?.isSecurityKey == false)
        #expect(info?.hasMoreData == true)
        #expect(info?.usbEnabled.contains(.fido2) == true)
        #expect(info?.usbEnabled.contains(.openpgp) == true)
        #expect(info?.usbEnabled.contains(.otp) == false)
        #expect(info?.usbEnabled.displayLabels == ["FIDO2", "OpenPGP", "PIV", "OATH", "HSM"])
    }

    @Test func decodesBCDFirmwareAndProductIDs() {
        #expect(YubiKeyManagementParser.firmwareFromBCD(0x0580) == "5.8.0")
        #expect(YubiKeyManagementParser.firmwareFromBCD(0x0543) == "5.4.3")
        #expect(YubiKeyManagementParser.capabilitiesFromProductID(0x0406) == [.u2f, .fido2, .ccid])
        #expect(YubiKeyManagementParser.capabilitiesFromProductID(0x0407) == [.otp, .u2f, .fido2, .ccid])
    }

    @Test func mergesManagementInfoAndResolvesExactOrSuffixNicknames() {
        let base = ConnectedYubiKey(
            id: "usb-34603008",
            deviceKey: "dev-1",
            locationID: 0x0210_0000,
            productName: "YubiKey FIDO+CCID",
            productID: 0x0406,
            firmwareVersion: "5.8.0",
            enabledCapabilities: [.u2f, .fido2, .ccid]
        )
        let mgmt = YubiKeyDeviceInfo(
            serial: 12_345_678,
            firmwareVersion: "5.8.0",
            formFactor: .usbCNano,
            isFIPS: false,
            isSecurityKey: false,
            usbSupported: [.otp, .u2f, .fido2, .openpgp, .piv, .oath],
            usbEnabled: [.u2f, .fido2, .openpgp, .piv, .oath]
        )
        let merged = base.merging(management: mgmt, slotName: "Yubico YubiKey FIDO+CCID")
        #expect(merged.id == "12345678")
        #expect(merged.displayModel == "YubiKey 5C Nano")
        #expect(merged.displayName(nicknames: [:]) == "YubiKey 5C Nano")
        #expect(merged.displayName(nicknames: ["5678": "work-nano"]) == "work-nano")
        #expect(merged.displayName(nicknames: ["5678": "work-nano", "12345678": "exact-nano"]) == "exact-nano")
    }
}
