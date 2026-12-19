import Testing
@testable import YKBarCore

@Suite("CTAPHIDParser")
struct CTAPHIDParserTests {
    @Test func parsesKeepaliveUPNeeded() {
        let packet: [UInt8] = [0x72, 0xA9, 0x28, 0x70, 0xBB, 0x00, 0x01, 0x02]
        let event = CTAPHIDParser.parse(packet)
        #expect(event == FIDOReportEvent(channel: 0x72A9_2870, kind: .touchNeeded))
    }

    @Test func parsesKeepaliveProcessing() {
        let packet: [UInt8] = [0x72, 0xA9, 0x28, 0x70, 0xBB, 0x00, 0x01, 0x01]
        let event = CTAPHIDParser.parse(packet)
        #expect(event == FIDOReportEvent(channel: 0x72A9_2870, kind: .processing))
    }

    @Test func parsesCompletionReply() {
        let packet: [UInt8] = [0x72, 0xA9, 0x28, 0x70, 0x90, 0x00, 0x01, 0x2E]
        let event = CTAPHIDParser.parse(packet)
        #expect(event == FIDOReportEvent(channel: 0x72A9_2870, kind: .completed))
    }

    @Test func parsesErrorPacket() {
        let packet: [UInt8] = [0x72, 0xA9, 0x28, 0x70, 0xBF, 0x00, 0x01, 0x2D]
        let event = CTAPHIDParser.parse(packet)
        #expect(event == FIDOReportEvent(channel: 0x72A9_2870, kind: .error(0x2D)))
    }

    @Test func ignoresContinuationAndBroadcastPackets() {
        let continuation: [UInt8] = [0x72, 0xA9, 0x28, 0x70, 0x00, 0x00, 0x00, 0x00]
        let broadcast: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0x86, 0x00, 0x08, 0x00]
        let tooShort: [UInt8] = [0x72, 0xA9, 0x28, 0x70, 0xBB, 0x00]
        #expect(CTAPHIDParser.parse(continuation) == nil)
        #expect(CTAPHIDParser.parse(broadcast) == nil)
        #expect(CTAPHIDParser.parse(tooShort) == nil)
    }
}
