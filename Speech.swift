import AVFoundation
import CoreMedia
import Speech

/// Apple's on-device speech recognizer (SpeechAnalyzer + SpeechTranscriber, macOS 26+).
/// `feed` is called from the audio thread; everything else from the main actor.
final class SpeechEngine: @unchecked Sendable {
  private let lock = NSLock()
  private var analyzer: SpeechAnalyzer?
  private var input: AsyncStream<AnalyzerInput>.Continuation?
  private var resultsTask: Task<Void, Never>?
  private var format: AVAudioFormat?
  private var converter: AVAudioConverter?
  private var framesFed: Int64 = 0
  private var lastFeedHostTime: CFTimeInterval = 0

  struct Failure: LocalizedError {
    let errorDescription: String?
  }

  static func supportedLocales() async -> [String] {
    await SpeechTranscriber.supportedLocales.map { $0.identifier(.bcp47) }
  }

  static func resolve(_ id: String) async -> String? {
    await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: id))?.identifier(.bcp47)
  }

  /// Loads (downloading once if needed) the model for `localeID` and starts listening.
  /// Results arrive as (isFinal, text, audio end in seconds).
  func start(
    localeID: String,
    progress: @escaping @MainActor (Int) -> Void,
    onResult: @escaping @MainActor (Bool, String, Double) -> Void
  ) async throws -> String {
    await stop()
    guard SpeechTranscriber.isAvailable else {
      throw Failure(errorDescription: "Apple's speech recognition isn't available on this Mac.")
    }
    guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: localeID)) else {
      throw Failure(errorDescription: "That language isn't supported.")
    }
    let transcriber = SpeechTranscriber(
      locale: locale, transcriptionOptions: [],
      reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])

    let installed = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }
    if !installed.contains(locale.identifier(.bcp47)) {
      _ = try? await AssetInventory.reserve(locale: locale)
    }
    if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
      let p = request.progress
      let poll = Task {
        while !Task.isCancelled {
          await progress(Int(p.fractionCompleted * 100))
          try? await Task.sleep(for: .milliseconds(400))
        }
      }
      defer { poll.cancel() }
      try await request.downloadAndInstall()
    }

    let fmt =
      await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
      ?? AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    let analyzer = SpeechAnalyzer(
      modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
    try await analyzer.prepareToAnalyze(in: fmt)
    let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .unbounded)

    let task = Task.detached {
      do {
        for try await r in transcriber.results {
          let end = r.range.end.seconds
          await onResult(r.isFinal, String(r.text.characters), end.isFinite ? end : 0)
        }
      } catch {}
    }
    try await analyzer.start(inputSequence: stream)

    lock.withLock {
      self.format = fmt
      self.converter = nil
      self.framesFed = 0
      self.lastFeedHostTime = CACurrentMediaTime()
      self.input = continuation
      self.analyzer = analyzer
      self.resultsTask = task
    }
    return locale.identifier(.bcp47)
  }

  /// Audio thread: convert to the recognizer's format and queue it.
  func feed(_ buffer: AVAudioPCMBuffer) {
    lock.lock()
    defer { lock.unlock() }
    guard let input, let format else { return }
    if converter == nil || converter!.inputFormat != buffer.format {
      converter = AVAudioConverter(from: buffer.format, to: format)
      converter?.downmix = true
    }
    guard let converter else { return }
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 64
    guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
    var given = false
    var error: NSError?
    let status = converter.convert(to: out, error: &error) { _, outStatus in
      if given {
        outStatus.pointee = .noDataNow
        return nil
      }
      given = true
      outStatus.pointee = .haveData
      return buffer
    }
    guard status != .error, out.frameLength > 0 else { return }
    framesFed += Int64(out.frameLength)
    lastFeedHostTime = CACurrentMediaTime()
    input.yield(AnalyzerInput(buffer: out))
  }

  /// When (CACurrentMediaTime) the audio at `second` on the recognizer's timeline was played.
  func hostTime(ofAudioSecond second: Double) -> CFTimeInterval {
    lock.withLock {
      guard let format else { return CACurrentMediaTime() }
      return lastFeedHostTime - (Double(framesFed) / format.sampleRate - second)
    }
  }

  func stop() async {
    let (analyzer, input, task) = lock.withLock {
      let parts = (self.analyzer, self.input, self.resultsTask)
      self.analyzer = nil
      self.input = nil
      self.resultsTask = nil
      self.format = nil
      self.converter = nil
      return parts
    }
    input?.finish()
    await analyzer?.cancelAndFinishNow()
    task?.cancel()
  }
}
