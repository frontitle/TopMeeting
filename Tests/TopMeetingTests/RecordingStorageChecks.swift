import AVFoundation
import Foundation

extension CoreChecks {
    static func decodedFixture(_ url: URL) throws -> Data {
        let file = try AVAudioFile(forReading:url, commonFormat:.pcmFormatInt16, interleaved:true)
        let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat, frameCapacity:2048)!
        var data = Data()
        while file.framePosition < file.length {
            try file.read(into:buffer)
            guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let samples = buffer.audioBufferList.pointee.mBuffers
            data.append(samples.mData!.assumingMemoryBound(to:UInt8.self), count:Int(samples.mDataByteSize))
        }
        return data
    }

    static func checkRecordingStorage(at directory: URL) async throws {
        // Independent stereo channels and an odd final packet exercise channel order, seeking and tails.
        let url = directory.appendingPathComponent("stereo.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate:44100, channels:2)!
        let input = AVAudioPCMBuffer(pcmFormat:format, frameCapacity:2048)!
        let capture = try RecordingStorage.makeCaptureFile(at:url, inputFormat:format)
        let frames = 948_001
        for offset in stride(from:0, to:frames, by:Int(input.frameCapacity)) {
            input.frameLength = AVAudioFrameCount(min(Int(input.frameCapacity), frames-offset))
            for frame in 0..<Int(input.frameLength) {
                input.floatChannelData![0][frame] = Float(sin(Double(offset+frame)*0.03)*0.04)
                input.floatChannelData![1][frame] = Float(cos(Double(offset+frame)*0.06)*0.0005)
            }
            try capture.write(from:input)
        }
        let active = try await RecordingStorage.compact(url)
        try check(active == 0,"A live/paused recording was compacted")
        capture.close()
        let before = try AVAudioFile(forReading:url, commonFormat:.pcmFormatInt16, interleaved:true)
        try check(before.fileFormat.commonFormat == .pcmFormatInt16 && before.length == frames, "Capture format or frame count changed")
        func sampleAtEnd(_ file: AVAudioFile) throws -> Data {
            file.framePosition = file.length - 301
            let samples = AVAudioPCMBuffer(pcmFormat:file.processingFormat, frameCapacity:301)!
            try file.read(into:samples)
            return Data(bytes:samples.int16ChannelData![0], count:Int(samples.frameLength)*4)
        }
        let expected = try sampleAtEnd(before)
        async let first = RecordingStorage.compact(url)
        async let retry = RecordingStorage.compact(url)
        let savings = try await [first, retry]
        try check(savings.min() == 0 && (savings.max() ?? 0) > 0, "Concurrent retries did not compact once")
        let after = try AVAudioFile(forReading:url, commonFormat:.pcmFormatInt16, interleaved:true)
        let actual = try sampleAtEnd(after)
        try check(after.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatAppleLossless &&
                  after.fileFormat.channelCount == 2 && after.fileFormat.sampleRate == 44100 &&
                  after.length == before.length && actual == expected, "Compressed CAF lost seek, timing, or quiet stereo samples")

        let broken = directory.appendingPathComponent("corrupt.caf")
        let bytes = Data("incomplete recording".utf8)
        try bytes.write(to:broken)
        do { _ = try await RecordingStorage.compact(broken); throw Gateway.error("Corrupt recording was accepted") }
        catch {
            let retained = try Data(contentsOf:broken)
            try check(error.localizedDescription != "Corrupt recording was accepted" && retained == bytes, "Failed compression replaced the original")
        }
    }
}
