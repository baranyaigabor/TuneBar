import CoreAudio
import Testing

@Suite struct AggregateCompositionTests {
    @Test func holdsTheTargetAndTheDriftCompensatedTap() throws {
        let composition = AggregateComposition.make(tapUID: "tap", deviceUID: "usb", nested: nil)
        #expect(composition[kAudioAggregateDeviceIsPrivateKey] as? Bool == true)
        #expect(composition[kAudioAggregateDeviceMainSubDeviceKey] as? String == "usb")
        let devices = try #require(composition[kAudioAggregateDeviceSubDeviceListKey] as? [[String: Any]])
        #expect(devices.map { $0[kAudioSubDeviceUIDKey] as? String } == ["usb"])
        let tap = try #require((composition[kAudioAggregateDeviceTapListKey] as? [[String: Any]])?.first)
        #expect(tap[kAudioSubTapUIDKey] as? String == "tap")
        #expect(tap[kAudioSubTapDriftCompensationKey] as? Bool == true)
        #expect(OwnedAggregate.owns(uid: try #require(composition[kAudioAggregateDeviceUIDKey] as? String)))
    }

    @Test func multiOutputTargetIsFlattened() throws {
        let nested: [String: Any] = [
            kAudioAggregateDeviceMainSubDeviceKey: "hdmi",
            kAudioAggregateDeviceIsStackedKey: 1,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: "speakers"], [kAudioSubDeviceUIDKey: "hdmi"]]
        ]
        let composition = AggregateComposition.make(tapUID: "tap", deviceUID: "multi", nested: nested)
        #expect(composition[kAudioAggregateDeviceMainSubDeviceKey] as? String == "hdmi")
        #expect(composition[kAudioAggregateDeviceIsStackedKey] as? Int == 1)
        #expect((composition[kAudioAggregateDeviceSubDeviceListKey] as? [[String: Any]])?.count == 2)
    }
}
