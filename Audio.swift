import AVFoundation
import CoreAudio

/// Captures everything the Mac is playing with a Core Audio process tap
/// (macOS 14.2+). Needs the "System Audio Recording" permission; macOS asks once.
final class SystemAudioTap {
  /// Called on a background queue with each captured buffer (valid only during the call).
  var onBuffer: ((AVAudioPCMBuffer) -> Void)?
  /// Test mode: tap only these processes and mute them while tapped.
  var onlyProcesses: [pid_t] = []

  private var tapID = AudioObjectID(kAudioObjectUnknown)
  private var aggregateID = AudioObjectID(kAudioObjectUnknown)
  private var procID: AudioDeviceIOProcID?
  private let queue = DispatchQueue(label: "local.captioner.tap", qos: .userInteractive)
  private var deviceListener: AudioObjectPropertyListenerBlock?
  private var subList: UnsafeMutableAudioBufferListPointer?

  struct Failure: LocalizedError {
    let what: String
    let status: OSStatus
    var errorDescription: String? { "Couldn't \(what) (error \(status))." }
  }

  func start() throws {
    stop()
    let desc: CATapDescription
    if onlyProcesses.isEmpty {
      desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
      desc.muteBehavior = .unmuted
    } else {
      let objects = onlyProcesses.compactMap(Self.processObject(for:))
      desc = CATapDescription(stereoMixdownOfProcesses: objects)
      desc.muteBehavior = .mutedWhenTapped
    }
    desc.uuid = UUID()
    desc.name = "Captioner"
    desc.isPrivate = true

    try check(AudioHardwareCreateProcessTap(desc, &tapID), "create the system audio tap")

    var asbd = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    try check(AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &asbd), "read the tap's audio format")
    guard let format = AVAudioFormat(streamDescription: &asbd) else {
      throw Failure(what: "understand the tap's audio format", status: -1)
    }

    let outputUID = try Self.defaultOutputUID()
    let aggregate: [String: Any] = [
      kAudioAggregateDeviceNameKey: "Captioner",
      kAudioAggregateDeviceUIDKey: UUID().uuidString,
      kAudioAggregateDeviceMainSubDeviceKey: outputUID,
      kAudioAggregateDeviceIsPrivateKey: true,
      kAudioAggregateDeviceIsStackedKey: false,
      kAudioAggregateDeviceTapAutoStartKey: true,
      kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
      kAudioAggregateDeviceTapListKey: [
        [kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]
      ],
    ]
    try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "create the capture device")

    // The tap's streams come last in the input list (after any inputs the
    // output device itself has, e.g. a headset mic).
    let needed = format.isInterleaved ? 1 : Int(format.channelCount)
    let sub = AudioBufferList.allocate(maximumBuffers: needed)
    subList = sub

    try check(
      AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { [weak self] _, input, _, _, _ in
        guard let self, let onBuffer = self.onBuffer else { return }
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard list.count >= needed else { return }
        let ptr: UnsafePointer<AudioBufferList>
        if list.count == needed {
          ptr = input
        } else {
          for i in 0..<needed { sub[i] = list[list.count - needed + i] }
          ptr = UnsafePointer(sub.unsafePointer)
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: ptr, deallocator: nil),
          buffer.frameLength > 0
        else { return }
        onBuffer(buffer)
      }, "set up audio capture")
    try check(AudioDeviceStart(aggregateID, procID), "start audio capture")
    watchOutputDevice()
  }

  func stop() {
    if let listener = deviceListener {
      var addr = Self.defaultOutputAddress
      AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main, listener)
      deviceListener = nil
    }
    if aggregateID != kAudioObjectUnknown {
      AudioDeviceStop(aggregateID, procID)
      if let procID { AudioDeviceDestroyIOProcID(aggregateID, procID) }
      AudioHardwareDestroyAggregateDevice(aggregateID)
    }
    if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
    procID = nil
    aggregateID = AudioObjectID(kAudioObjectUnknown)
    tapID = AudioObjectID(kAudioObjectUnknown)
    queue.sync {}  // let any in-flight callback finish before freeing its scratch list
    subList?.unsafeMutablePointer.deallocate()
    subList = nil
  }

  // Headphones plugged in / AirPods connected: rebuild on the new output device.
  private func watchOutputDevice() {
    var addr = Self.defaultOutputAddress
    let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      guard let self, self.aggregateID != kAudioObjectUnknown else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { try? self.start() }
    }
    deviceListener = listener
    AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main, listener)
  }

  private static var defaultOutputAddress = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain)

  private static func defaultOutputUID() throws -> String {
    var device = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    var addr = defaultOutputAddress
    let s1 = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device)
    guard s1 == noErr else { throw Failure(what: "find the output device", status: s1) }
    var uid: Unmanaged<CFString>?
    size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    addr.mSelector = kAudioDevicePropertyDeviceUID
    let s2 = AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &uid)
    guard s2 == noErr, let uid else { throw Failure(what: "read the output device", status: s2) }
    return uid.takeRetainedValue() as String
  }

  static func processObject(for pid: pid_t) -> AudioObjectID? {
    var pid = pid
    var object = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    let status = AudioObjectGetPropertyData(
      AudioObjectID(kAudioObjectSystemObject), &addr, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
    return status == noErr && object != kAudioObjectUnknown ? object : nil
  }

  private func check(_ status: OSStatus, _ what: String) throws {
    if status != noErr { throw Failure(what: what, status: status) }
  }
}
