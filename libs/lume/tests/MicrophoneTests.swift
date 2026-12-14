import ArgumentParser
import Foundation
import Testing
import Virtualization

@testable import lume

@Test("Microphone input requires an explicit CLI opt-in")
func microphoneCLIParsing() throws {
    #expect(try !Run.parse(["test-vm"]).microphone)
    #expect(try Run.parse(["test-vm", "--microphone"]).microphone)
    let arguments = DetachedVMRunner.childArguments(from: [
        "lume", "run", "test-vm", "--detach", "--microphone",
    ])
    #expect(try Run.parse(Array(arguments.dropFirst())).microphone)
}

@Test("HTTP microphone option defaults off and accepts explicit true or false")
func microphoneHTTPParsing() throws {
    for (body, expected) in [("{}", false), (#"{"microphone":false}"#, false),
                             (#"{"microphone":true}"#, true)] {
        let request = try JSONDecoder().decode(RunVMRequest.self, from: Data(body.utf8))
        #expect((request.microphone ?? false) == expected)
    }
}

@MainActor
@Test("VM audio retains speaker output and adds host input only on opt-in", arguments: [false, true])
func microphoneAudioConfiguration(enabled: Bool) throws {
    // Inspect configuration only: no VM or host audio stream is started.
    let config = VZVirtualMachineConfiguration()
    HostDeviceOptions.all.apply(to: config, microphone: enabled)
    let device = try #require(config.audioDevices.first as? VZVirtioSoundDeviceConfiguration)
    let inputs = device.streams.compactMap { $0 as? VZVirtioSoundDeviceInputStreamConfiguration }
    let outputs = device.streams.compactMap { $0 as? VZVirtioSoundDeviceOutputStreamConfiguration }
    #expect(inputs.count == (enabled ? 1 : 0))
    #expect(outputs.count == 1)
    #expect(device.streams.count == (enabled ? 2 : 1))
    #expect(outputs.first?.sink is VZHostAudioOutputStreamSink)
    if enabled {
        #expect(inputs.first?.source is VZHostAudioInputStreamSource)
    }
}
