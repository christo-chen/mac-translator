import AppKit
import Speech
import AVFoundation
import ScreenCaptureKit

/// Samples are copied while their CMSampleBuffer is alive. No file or recording output exists.
private final class CaptionAudioInput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let deliver: @Sendable (AVAudioPCMBuffer) -> Void
    private let failure: @Sendable (Error) -> Void
    private var stream: SCStream?
    private var engine: AVAudioEngine?
    private let queue = DispatchQueue(label: "translator.caption.audio")
    init(deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void,failure: @escaping @Sendable (Error) -> Void) { self.deliver = deliver; self.failure = failure }
    func start(_ source: CaptionSource) async throws {
        if source == .microphone {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw CaptionServiceError.microphonePermission }
            try Task.checkCancellation()
            let engine = AVAudioEngine()
            let node = engine.inputNode, format = node.outputFormat(forBus: 0)
            guard format.sampleRate > 0,format.channelCount > 0 else { throw AppFailure("没有可用的麦克风输入") }
            if #available(macOS 27,*),MacOSCompatibility.current.usesModernAudio {
                try node.installAudioTap(onBus: 0,bufferSize: AVAudioFrameCount(format.sampleRate*0.1),format: format) { [deliver] buffer,_ in
                    deliver(CaptionPCM.copy(buffer))
                }
            } else {
                node.installTap(onBus: 0,bufferSize: AVAudioFrameCount(format.sampleRate*0.1),format: format) { [deliver,failure] buffer,_ in
                    do { deliver(try CaptionPCM.copy(buffer)) } catch { failure(error) }
                }
            }
            self.engine = engine
            do { try engine.start() } catch { engine.inputNode.removeTap(onBus: 0); self.engine = nil; throw error }
        } else {
            guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else { throw CaptionServiceError.capturePermission }
            let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly: true)
            try Task.checkCancellation()
            guard let display = content.displays.first else { throw AppFailure("未找到可用于系统音频捕获的屏幕") }
            let filter = SCContentFilter(display: display,excludingApplications: [],exceptingWindows: [])
            let configuration = SCStreamConfiguration()
            configuration.capturesAudio = true; configuration.excludesCurrentProcessAudio = true
            configuration.sampleRate = 48000; configuration.channelCount = 1
            // Only audio output is registered. Screen frames are never requested or consumed.
            let stream = SCStream(filter: filter,configuration: configuration,delegate: self)
            try stream.addStreamOutput(self,type: .audio,sampleHandlerQueue: queue)
            self.stream = stream
            do { try await stream.startCapture() } catch { self.stream = nil; throw error }
        }
    }
    func stop() async {
        if let engine { engine.stop(); engine.inputNode.removeTap(onBus: 0); self.engine = nil }
        let previous = stream; stream = nil; try? await previous?.stopCapture()
    }
    func stream(_ stream: SCStream,didStopWithError error: Error) {
        #if APP_STORE
        failure(AppFailure("电脑声音采集中断。请检查屏幕与系统音频录制权限，或选择麦克风。"))
        #else
        failure(error)
        #endif
    }
    func stream(_ stream: SCStream,didOutputSampleBuffer sampleBuffer: CMSampleBuffer,of type: SCStreamOutputType) {
        guard type == .audio,CMSampleBufferDataIsReady(sampleBuffer),let description = sampleBuffer.formatDescription else { return }
        guard let format = CaptionPCM.format(description) else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format,frameCapacity: AVAudioFrameCount(sampleBuffer.numSamples)) else { return }
        buffer.frameLength = buffer.frameCapacity
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer,at: 0,frameCount: Int32(buffer.frameLength),into: buffer.mutableAudioBufferList)
        if status == noErr { deliver(buffer) } else { failure(AppFailure("系统音频缓冲转换失败（\(status)）")) }
    }
}
private final class CaptionAnalyzerFeed: @unchecked Sendable {
    let converter: CaptionAnalyzerConverter
    let continuation: AsyncStream<AnalyzerInput>.Continuation
    let lock = NSLock()
    init(converter: CaptionAnalyzerConverter,continuation: AsyncStream<AnalyzerInput>.Continuation) { self.converter = converter; self.continuation = continuation }
    func append(_ buffer: AVAudioPCMBuffer) throws {
        lock.lock(); defer { lock.unlock() }
        for input in try converter.convert(buffer) {
            if case .dropped = continuation.yield(input) { throw AppFailure("音频识别处理积压，已停止收听；请重新开始") }
        }
    }
}
private final class LegacyCaptionFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    func replace(_ value: SFSpeechAudioBufferRecognitionRequest?) { lock.lock(); defer { lock.unlock() }; request?.endAudio(); request = value }
    func append(_ buffer: AVAudioPCMBuffer) { lock.lock(); defer { lock.unlock() }; request?.append(buffer) }
}
@MainActor private final class LegacyCaptionSession {
    let recognizer: SFSpeechRecognizer
    let feed = LegacyCaptionFeed()
    let update: (CaptionUpdate) -> Void
    let failure: (Error) -> Void
    private var task: SFSpeechRecognitionTask?
    private var ticket = UUID()
    init(recognizer: SFSpeechRecognizer,update: @escaping (CaptionUpdate) -> Void,failure: @escaping (Error) -> Void) { self.recognizer = recognizer; self.update = update; self.failure = failure }
    func begin() {
        ticket = UUID(); let current = ticket
        task?.cancel()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true; request.shouldReportPartialResults = true
        feed.replace(request)
        task = recognizer.recognitionTask(with: request) { [weak self] result,error in
            Task { @MainActor in
                guard let self,current == self.ticket else { return }
                if let result {
                    let transcription = result.bestTranscription
                    let segments = transcription.segments
                    let duration = max(0,(segments.last.map { $0.timestamp+$0.duration } ?? 0)-(segments.first?.timestamp ?? 0))
                    self.update(CaptionUpdate(key: current.uuidString,text: transcription.formattedString,final: result.isFinal,audioDuration: duration))
                    if result.isFinal { self.begin(); return }
                }
                if let error { self.failure(error) }
            }
        }
    }
    func stop() { ticket = UUID(); feed.replace(nil); task?.cancel(); task = nil }
}
@MainActor final class SystemCaptionRecognizer: CaptionRecognizer {
    private var audio: CaptionAudioInput?
    private var analyzer: SpeechAnalyzer?
    private var feed: CaptionAnalyzerFeed?
    private var resultsTask: Task<Void,Never>?
    private var legacy: LegacyCaptionSession?
    private var ticket = UUID()
    func start(source: CaptionSource,language: CaptionLanguage,update: @escaping (CaptionUpdate) -> Void,failure: @escaping (Error) -> Void) async throws {
        await stop()
        do { try await prepare(source: source,language: language,update: update,failure: failure) }
        catch { await stop(); throw error }
    }
    private func prepare(source: CaptionSource,language: CaptionLanguage,update: @escaping (CaptionUpdate) -> Void,failure: @escaping (Error) -> Void) async throws {
        let current = ticket
        if SpeechTranscriber.isAvailable,let locale = await SpeechTranscriber.supportedLocale(equivalentTo: language.locale) {
            let transcriber = SpeechTranscriber(locale: locale,preset: .progressiveTranscription)
            let status = await AssetInventory.status(forModules: [transcriber])
            guard status == .installed else { throw status == .unsupported ? CaptionServiceError.unsupported : CaptionServiceError.speechDownload }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw CaptionServiceError.unsupported }
            try Task.checkCancellation(); guard current == ticket else { throw CancellationError() }
            let analyzer = SpeechAnalyzer(modules: [transcriber]); self.analyzer = analyzer
            let pair = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(128))
            let feed = CaptionAnalyzerFeed(converter: CaptionAnalyzerConverter(format: format),continuation: pair.continuation)
            self.feed = feed
            try await analyzer.prepareToAnalyze(in: format)
            try Task.checkCancellation(); guard current == ticket else { throw CancellationError() }
            try await analyzer.start(inputSequence: pair.stream)
            resultsTask = Task {
                do {
                    for try await result in transcriber.results {
                        guard current == ticket,!Task.isCancelled else { return }
                        update(CaptionUpdate(key: "\(result.range.start.value)/\(result.range.start.timescale)",text: String(result.text.characters),final: result.isFinal,audioDuration: result.range.duration.seconds))
                    }
                } catch { if current == ticket && !Task.isCancelled { failure(error) } }
            }
            audio = CaptionAudioInput(deliver: { buffer in
                do { try feed.append(buffer) } catch { Task { @MainActor in failure(error) } }
            },failure: { error in Task { @MainActor in failure(error) } })
        } else {
            let status = await withCheckedContinuation { continuation in SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) } }
            guard status == .authorized else { throw CaptionServiceError.speechPermission }
            guard let recognizer = SFSpeechRecognizer(locale: language.locale),recognizer.supportsOnDeviceRecognition,recognizer.isAvailable else { throw CaptionServiceError.unsupported }
            try Task.checkCancellation(); guard current == ticket else { throw CancellationError() }
            let session = LegacyCaptionSession(recognizer: recognizer,update: update,failure: failure)
            legacy = session; session.begin()
            let feed = session.feed
            audio = CaptionAudioInput(deliver: { buffer in feed.append(buffer) },failure: { error in Task { @MainActor in failure(error) } })
        }
        do {
            #if APP_STORE
            do { try await audio?.start(source) }
            catch where source == .computer && !(error is CancellationError) {
                if error as? CaptionServiceError == .capturePermission { throw error }
                throw AppFailure("电脑声音不可用。请检查屏幕与系统音频录制权限，或选择麦克风。")
            }
            #else
            try await audio?.start(source)
            #endif
            try Task.checkCancellation()
            guard current == ticket else { throw CancellationError() }
        } catch { await stop(); throw error }
    }
    func stop() async {
        ticket = UUID(); resultsTask?.cancel(); resultsTask = nil
        let input = audio; audio = nil; await input?.stop()
        feed?.continuation.finish(); feed = nil
        let previous = analyzer; analyzer = nil; await previous?.cancelAndFinishNow()
        legacy?.stop(); legacy = nil
    }
    func download(language: CaptionLanguage) async throws {
        guard SpeechTranscriber.isAvailable,let locale = await SpeechTranscriber.supportedLocale(equivalentTo: language.locale) else { throw CaptionServiceError.unsupported }
        let transcriber = SpeechTranscriber(locale: locale,preset: .progressiveTranscription)
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await installation.downloadAndInstall() }
    }
}
