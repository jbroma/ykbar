import Foundation
import IOKit
import IOKit.hid
import YKBarCore

/// Passively monitors connected YubiKey FIDO2/U2F HID interfaces (VID 0x1050, usage page 0xF1D0).
///
/// Combines two native IOKit signals so both non-seizing callers (browsers/WebAuthn) and
/// seizing callers (OpenSSH `ssh-sk-helper`, `libfido2`, `pam_u2f`) are detected with zero
/// polling and without ever writing to the HID device:
/// 1. `IOHIDManagerRegisterInputReportCallback` for direct `CTAPHID KEEPALIVE` reports.
/// 2. `IOServiceAddInterestNotification` on each matched YubiKey's `IOHIDDevice` service for
///    `kIOMessageServiceIsRequestingClose` (seize start) and `kIOMessageServiceWasClosed` (release).
final class FIDOMonitor {
    struct DeviceSnapshot: Sendable {
        let deviceKey: String
        let locationID: Int?
        let productName: String
        let productID: Int?
        let bcdDevice: Int?
        let usbSerial: String?
    }

    var onDeviceAdded: ((DeviceSnapshot) -> Void)?
    var onDeviceRemoved: ((String) -> Void)?
    var onReport: ((String, FIDOReportEvent, [Int32]) -> Void)?
    var onSeizeStarted: ((String, [Int32]) -> Void)?
    var onSeizeEnded: ((String) -> Void)?
    var verbose = false

    private var manager: IOHIDManager?
    private var notificationPort: IONotificationPortRef?
    private var devicesByObjectID: [ObjectIdentifier: String] = [:]
    private var devicesByKey: [String: IOHIDDevice] = [:]
    private var interestNotifiers: [String: io_object_t] = [:]
    private var interestContexts: [String: Unmanaged<InterestContext>] = [:]
    private var seizedKeys: Set<String> = []

    /// IOKit `IOMessage.h` codes emitted when another client seizes and releases a HID service.
    fileprivate nonisolated static let msgRequestingClose: UInt32 = 0xE000_0101
    fileprivate nonisolated static let msgWasClosed: UInt32 = 0xE000_0110

    func start() {
        guard manager == nil else { return }

        if let port = IONotificationPortCreate(kIOMainPortDefault) {
            let source = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            notificationPort = port
        }

        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [
            kIOHIDVendorIDKey as String: CTAPHIDParser.yubicoVendorID,
            kIOHIDDeviceUsagePageKey as String: CTAPHIDParser.fidoUsagePage,
            kIOHIDDeviceUsageKey as String: CTAPHIDParser.fidoUsage,
        ]
        IOHIDManagerSetDeviceMatching(mgr, match as CFDictionary)

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(mgr, fidoDeviceMatchedCallback, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, fidoDeviceRemovedCallback, ctx)
        IOHIDManagerRegisterInputReportCallback(mgr, fidoManagerReportCallback, ctx)
        IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)

        let status = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        if verbose {
            fputs("[ykbar] HID open status=0x\(String(status, radix: 16))\n", stderr)
        }
        guard status == kIOReturnSuccess else {
            IOHIDManagerUnscheduleFromRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            NSLog("YKBar: IOHIDManagerOpen failed with status 0x%x", status)
            return
        }
        manager = mgr
    }

    func stop() {
        for (_, notif) in interestNotifiers {
            IOObjectRelease(notif)
        }
        for (_, unmanaged) in interestContexts {
            unmanaged.release()
        }
        interestNotifiers.removeAll()
        interestContexts.removeAll()
        seizedKeys.removeAll()
        devicesByObjectID.removeAll()
        devicesByKey.removeAll()

        if let mgr = manager {
            IOHIDManagerUnscheduleFromRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            manager = nil
        }
        if let port = notificationPort {
            IONotificationPortDestroy(port)
            notificationPort = nil
        }
    }

    func clientPIDs(forDeviceKey key: String) -> [Int32] {
        guard let device = devicesByKey[key] else { return [] }
        return ProcessInspector.fidoClientPIDs(for: device)
    }

    fileprivate func handleDeviceMatched(_ device: IOHIDDevice) {
        let objID = ObjectIdentifier(device)
        guard devicesByObjectID[objID] == nil else { return }

        let key = deviceIdentifier(device)
        devicesByObjectID[objID] = key
        devicesByKey[key] = device
        registerInterest(for: device, deviceKey: key)

        let productName = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String)
            ?? "YubiKey"
        let productID = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int
        let bcdDevice = IOHIDDeviceGetProperty(device, kIOHIDVersionNumberKey as CFString) as? Int
        let locationID = IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? Int
        let usbSerial = (IOHIDDeviceGetProperty(device, kIOHIDSerialNumberKey as CFString) as? String)
            .flatMap { $0.isEmpty ? nil : $0 }

        onDeviceAdded?(
            DeviceSnapshot(
                deviceKey: key,
                locationID: locationID,
                productName: productName,
                productID: productID,
                bcdDevice: bcdDevice,
                usbSerial: usbSerial
            )
        )
    }

    fileprivate func handleDeviceRemoved(_ device: IOHIDDevice) {
        let objID = ObjectIdentifier(device)
        guard let key = devicesByObjectID.removeValue(forKey: objID) else { return }
        devicesByKey.removeValue(forKey: key)
        seizedKeys.remove(key)
        if let notif = interestNotifiers.removeValue(forKey: key) {
            IOObjectRelease(notif)
        }
        if let unmanaged = interestContexts.removeValue(forKey: key) {
            unmanaged.release()
        }
        onDeviceRemoved?(key)
    }

    fileprivate func handleInputReport(device: IOHIDDevice, event: FIDOReportEvent) {
        let objID = ObjectIdentifier(device)
        guard let key = devicesByObjectID[objID] else { return }
        let pids = event.kind == .touchNeeded ? ProcessInspector.fidoClientPIDs(for: device) : []
        onReport?(key, event, pids)
    }

    fileprivate func handleServiceInterest(deviceKey: String, messageType: UInt32) {
        if messageType == Self.msgRequestingClose {
            guard !seizedKeys.contains(deviceKey) else { return }
            seizedKeys.insert(deviceKey)
            let pids = clientPIDs(forDeviceKey: deviceKey)
            if verbose {
                fputs("[ykbar] HID seized key=\(deviceKey) pids=\(pids)\n", stderr)
            }
            onSeizeStarted?(deviceKey, pids)
        } else if messageType == Self.msgWasClosed {
            guard seizedKeys.remove(deviceKey) != nil else { return }
            if verbose {
                fputs("[ykbar] HID released key=\(deviceKey)\n", stderr)
            }
            onSeizeEnded?(deviceKey)
        }
    }

    private func registerInterest(for device: IOHIDDevice, deviceKey: String) {
        guard let port = notificationPort else { return }
        let service = IOHIDDeviceGetService(device)
        guard service != 0 else { return }

        let ctx = InterestContext(monitor: self, deviceKey: deviceKey)
        let unmanaged = Unmanaged.passRetained(ctx)
        var notif = io_object_t()
        let kr = IOServiceAddInterestNotification(
            port,
            service,
            kIOGeneralInterest,
            fidoServiceInterestCallback,
            unmanaged.toOpaque(),
            &notif
        )
        if kr == KERN_SUCCESS {
            interestNotifiers[deviceKey] = notif
            interestContexts[deviceKey] = unmanaged
        } else {
            unmanaged.release()
        }
    }

    private func deviceIdentifier(_ device: IOHIDDevice) -> String {
        if let loc = IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? Int {
            return "hid-\(loc)"
        }
        return "hid-\(ObjectIdentifier(device).hashValue)"
    }
}

private final class InterestContext {
    weak var monitor: FIDOMonitor?
    let deviceKey: String

    init(monitor: FIDOMonitor, deviceKey: String) {
        self.monitor = monitor
        self.deviceKey = deviceKey
    }
}

private nonisolated func fidoDeviceMatchedCallback(
    context: UnsafeMutableRawPointer?,
    result _: IOReturn,
    sender _: UnsafeMutableRawPointer?,
    device: IOHIDDevice
) {
    guard let context else { return }
    nonisolated(unsafe) let dev = device
    let monitor = Unmanaged<FIDOMonitor>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated {
        monitor.handleDeviceMatched(dev)
    }
}

private nonisolated func fidoDeviceRemovedCallback(
    context: UnsafeMutableRawPointer?,
    result _: IOReturn,
    sender _: UnsafeMutableRawPointer?,
    device: IOHIDDevice
) {
    guard let context else { return }
    nonisolated(unsafe) let dev = device
    let monitor = Unmanaged<FIDOMonitor>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated {
        monitor.handleDeviceRemoved(dev)
    }
}

private nonisolated func fidoManagerReportCallback(
    context: UnsafeMutableRawPointer?,
    result _: IOReturn,
    sender: UnsafeMutableRawPointer?,
    type _: IOHIDReportType,
    reportID _: UInt32,
    report: UnsafeMutablePointer<UInt8>,
    reportLength: CFIndex
) {
    guard let context, let sender, reportLength > 0 else { return }
    let buffer = UnsafeBufferPointer(start: report, count: Int(reportLength))
    guard let event = CTAPHIDParser.parse(buffer) else { return }
    let monitor = Unmanaged<FIDOMonitor>.fromOpaque(context).takeUnretainedValue()
    nonisolated(unsafe) let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
    MainActor.assumeIsolated {
        monitor.handleInputReport(device: device, event: event)
    }
}

private nonisolated func fidoServiceInterestCallback(
    refCon: UnsafeMutableRawPointer?,
    service _: io_service_t,
    messageType: UInt32,
    messageArgument _: UnsafeMutableRawPointer?
) {
    guard let refCon else { return }
    guard messageType == FIDOMonitor.msgRequestingClose || messageType == FIDOMonitor.msgWasClosed else {
        return
    }
    let ctx = Unmanaged<InterestContext>.fromOpaque(refCon).takeUnretainedValue()
    MainActor.assumeIsolated {
        ctx.monitor?.handleServiceInterest(deviceKey: ctx.deviceKey, messageType: messageType)
    }
}
