import AVFoundation
import Speech

enum CaptionPCM {
    @available(macOS 27,*)
    static func copy(_ input: AVReadOnlyAudioPCMBuffer) -> AVAudioPCMBuffer { AVAudioPCMBuffer(copying: input) }

    /// Copies every AudioBuffer, including interleaved formats, before the tap returns.
    static func copy(_ input: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        guard let output = AVAudioPCMBuffer(pcmFormat: input.format,frameCapacity: max(1,input.frameLength)) else { throw AppFailure("音频缓冲复制失败") }
        output.frameLength = input.frameLength
        let source = UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList),destination = UnsafeMutableAudioBufferListPointer(output.mutableAudioBufferList)
        guard source.count == destination.count else { throw AppFailure("音频缓冲格式不一致") }
        for index in source.indices {
            let count = Int(source[index].mDataByteSize)
            if count == 0 { continue }
            guard count <= Int(destination[index].mDataByteSize),let from = source[index].mData,let to = destination[index].mData else { throw AppFailure("音频缓冲复制失败") }
            memcpy(to,from,count)
        }
        return output
    }
    static func format(_ description: CMAudioFormatDescription,compatibility: MacOSCompatibility = .current) -> AVAudioFormat? {
        if #available(macOS 27,*),compatibility.usesModernAudio { return AVAudioFormat(formatDescription: description) }
        return AVAudioFormat(cmAudioFormatDescription: description)
    }
}

/// One converter per stream/format, preserving resampling state between callbacks.
final class CaptionPCMConverter {
    let outputFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    init(outputFormat: AVAudioFormat) { self.outputFormat = outputFormat }
    func convert(_ input: AVAudioPCMBuffer) throws -> [AVAudioPCMBuffer] {
        guard input.frameLength > 0 else { return [] }
        if input.format == outputFormat { return [input] }
        if converter?.inputFormat != input.format {
            converter = AVAudioConverter(from: input.format,to: outputFormat)
            guard let converter else { throw AppFailure("音频识别格式转换失败") }
            converter.primeMethod = .none
        }
        guard let converter else { throw AppFailure("音频识别格式转换失败") }
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength)*outputFormat.sampleRate/input.format.sampleRate)+32)
        var supplied = false,results: [AVAudioPCMBuffer] = []
        while true {
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat,frameCapacity: capacity) else { throw AppFailure("音频识别缓冲分配失败") }
            var error: NSError?
            let status = converter.convert(to: output,error: &error) { _,state in
                if supplied { state.pointee = .noDataNow;return nil }
                supplied = true;state.pointee = .haveData;return input
            }
            if status == .error { throw error ?? (AppFailure("音频识别格式转换失败") as NSError) }
            if output.frameLength > 0 { results.append(output) }
            if status != .haveData { return results }
            if output.frameLength == 0 { throw AppFailure("音频识别格式转换未产生数据") }
        }
    }
}

final class CaptionAnalyzerConverter {
    let usesModernConverter: Bool
    private let convertBody: (AVAudioPCMBuffer) throws -> [AnalyzerInput]
    init(format: AVAudioFormat,compatibility: MacOSCompatibility = .current) {
        if #available(macOS 27,*),compatibility.usesModernAudio {
            let converter = AnalyzerInputConverter(analyzerFormat: format)
            usesModernConverter = true;convertBody = { try converter.convert($0,at: nil) }
        } else {
            let converter = CaptionPCMConverter(outputFormat: format)
            usesModernConverter = false;convertBody = { try converter.convert($0).map { AnalyzerInput(buffer: $0) } }
        }
    }
    func convert(_ input: AVAudioPCMBuffer) throws -> [AnalyzerInput] { try convertBody(input) }
}
