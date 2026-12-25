import CoreAudio
import Foundation

struct CoreAudioError: Error, Equatable {
    var operation: String
    var status: OSStatus

    static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else { throw CoreAudioError(operation: operation, status: status) }
    }
}

struct AudioProperty: Hashable, Sendable {
    var selector: AudioObjectPropertySelector
    var scope = kAudioObjectPropertyScopeGlobal
    var element = kAudioObjectPropertyElementMain

    init(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) {
        (self.selector, self.scope, self.element) = (selector, scope, element)
    }

    fileprivate var address: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }
}

/// Typed property access. Reads return `nil` when the object is gone or lacks the property.
extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    func has(_ property: AudioProperty) -> Bool {
        var address = property.address
        return AudioObjectHasProperty(self, &address)
    }

    func isSettable(_ property: AudioProperty) -> Bool {
        var address = property.address
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(self, &address)
            && AudioObjectIsPropertySettable(self, &address, &settable) == noErr && settable.boolValue
    }

    func read<Value: BitwiseCopyable>(_ property: AudioProperty, initial: Value) -> Value? {
        var address = property.address
        var size = UInt32(MemoryLayout<Value>.size)
        var value = initial
        let status = AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value)
        return status == noErr && size == MemoryLayout<Value>.size ? value : nil
    }

    func readFlag(_ property: AudioProperty) -> Bool? {
        read(property, initial: UInt32(0)).map { $0 != 0 }
    }

    func readArray<Value: BitwiseCopyable>(_ property: AudioProperty, of filler: Value) -> [Value] {
        var address = property.address
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var values = [Value](repeating: filler, count: Int(size) / MemoryLayout<Value>.stride)
        guard AudioObjectGetPropertyData(self, &address, 0, nil, &size, &values) == noErr else { return [] }
        // The list may have become shorter between the two calls.
        return Array(values.prefix(Int(size) / MemoryLayout<Value>.stride))
    }

    /// For properties whose value is a retained Core Foundation object.
    func readObject<Object: AnyObject>(_ property: AudioProperty, as type: Object.Type) -> Object? {
        var address = property.address
        var size = UInt32(MemoryLayout<Unmanaged<AnyObject>?>.size)
        var value: Unmanaged<AnyObject>?
        guard AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as? Object
    }

    func readString(_ property: AudioProperty) -> String? {
        readObject(property, as: NSString.self) as String?
    }

    func write<Value: BitwiseCopyable>(_ property: AudioProperty, _ value: Value) throws {
        var address = property.address
        var value = value
        try CoreAudioError.check(
            AudioObjectSetPropertyData(self, &address, 0, nil, UInt32(MemoryLayout<Value>.size), &value),
            "set property"
        )
    }

    func writeObject(_ property: AudioProperty, _ object: AnyObject) throws {
        var address = property.address
        var reference = Unmanaged.passUnretained(object)
        let status = withExtendedLifetime(object) {
            AudioObjectSetPropertyData(self, &address, 0, nil, UInt32(MemoryLayout.size(ofValue: reference)), &reference)
        }
        try CoreAudioError.check(status, "set property")
    }

    /// The object for a device UID, or `nil` while it is disconnected.
    static func device(uid: String) -> AudioObjectID? {
        var address = AudioProperty(kAudioHardwarePropertyTranslateUIDToDevice).address
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var device = AudioObjectID(kAudioObjectUnknown)
        var qualifier = Unmanaged.passUnretained(uid as CFString)
        let status = withExtendedLifetime(uid) {
            AudioObjectGetPropertyData(
                .system, &address, UInt32(MemoryLayout.size(ofValue: qualifier)), &qualifier, &size, &device
            )
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }
}

/// A Core Audio property listener that calls back on the main actor until `cancel()`.
///
/// Core Audio only gets a number, never a pointer, so a notification already in flight when the
/// listener is cancelled finds nothing to call instead of freed memory.
@MainActor
final class PropertyListener {
    private static var handlers: [Int: () -> Void] = [:]
    private static var lastToken = 0

    private let object: AudioObjectID
    private let property: AudioProperty
    private let token: Int

    init(_ object: AudioObjectID, _ property: AudioProperty, handler: @escaping () -> Void) {
        Self.lastToken += 1
        (self.object, self.property, token) = (object, property, Self.lastToken)
        Self.handlers[token] = handler
        var address = property.address
        // Fails only when the object is already gone, and then there is nothing left to observe.
        AudioObjectAddPropertyListener(object, &address, audioPropertyChanged, UnsafeMutableRawPointer(bitPattern: token))
    }

    func cancel() {
        guard Self.handlers.removeValue(forKey: token) != nil else { return }
        var address = property.address
        AudioObjectRemovePropertyListener(object, &address, audioPropertyChanged, UnsafeMutableRawPointer(bitPattern: token))
    }

    fileprivate static func fire(_ token: Int) { handlers[token]?() }
}

/// Runs on a Core Audio notification thread.
private func audioPropertyChanged(
    _: AudioObjectID, _: UInt32, _: UnsafePointer<AudioObjectPropertyAddress>, _ context: UnsafeMutableRawPointer?
) -> OSStatus {
    let token = Int(bitPattern: context)
    DispatchQueue.main.async { PropertyListener.fire(token) }
    return noErr
}

/// Aggregate devices TuneBar creates. They are private, but still visible to this process.
enum OwnedAggregate {
    static let uidPrefix = "com.baranyaigabor.tunebar.aggregate."

    static func makeUID() -> String { uidPrefix + UUID().uuidString }

    /// True for our aggregates, and for the ones the system builds inside a process that uses AVFoundation.
    static func owns(uid: String) -> Bool {
        uid.hasPrefix(uidPrefix) || uid.hasPrefix("CADefaultDeviceAggregate")
    }
}

extension AudioObjectID {
    /// The transport of an audio device.
    var transport: AudioTransport {
        AudioTransport(coreAudio: read(AudioProperty(kAudioDevicePropertyTransportType), initial: UInt32(0)) ?? 0)
    }
}

extension AudioTransport {
    init(coreAudio type: UInt32) {
        self = switch type {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeUSB: .usb
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
        case kAudioDeviceTransportTypeHDMI: .hdmi
        case kAudioDeviceTransportTypeDisplayPort: .displayPort
        case kAudioDeviceTransportTypeAirPlay: .airPlay
        case kAudioDeviceTransportTypeThunderbolt: .thunderbolt
        case kAudioDeviceTransportTypeVirtual: .virtual
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate: .aggregate
        default: .other
        }
    }
}
