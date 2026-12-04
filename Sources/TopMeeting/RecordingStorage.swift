import AVFoundation
import CryptoKit
import Darwin
import Foundation

enum RecordingStorage {
    private static let encoder = DispatchQueue(label:"TopMeeting.recording-compression", qos:.utility)

    static func makeCaptureFile(at url: URL, inputFormat: AVAudioFormat) throws -> AVAudioFile {
        var settings = inputFormat.settings
        settings[AVFormatIDKey] = kAudioFormatLinearPCM
        settings[AVLinearPCMBitDepthKey] = 16
        settings[AVLinearPCMIsFloatKey] = false
        settings[AVLinearPCMIsBigEndianKey] = false
        settings[AVLinearPCMIsNonInterleaved] = false
        let file = try AVAudioFile(forWriting:url, settings:settings, commonFormat:inputFormat.commonFormat,
                                   interleaved:inputFormat.isInterleaved)
        try FileManager.default.setAttributes([.posixPermissions:0o600], ofItemAtPath:url.path)
        return file
    }

    /// Compress a closed CAF in place. Readers can continue using the old file descriptor.
    /// A nonzero result is the space reclaimed after verifying every decoded PCM16 sample.
    static func compact(_ url: URL, includingLegacyPCM: Bool = false) async throws -> Int64 {
        try await withCheckedThrowingContinuation { continuation in
            encoder.async {
                continuation.resume(with:Result { try compactClosedFile(url, includingLegacyPCM:includingLegacyPCM) })
            }
        }
    }

    private static func compactClosedFile(_ url: URL, includingLegacyPCM: Bool) throws -> Int64 {
        let files = FileManager.default
        var original = stat()
        guard url.pathExtension.lowercased() == "caf" else { return 0 }
        guard lstat(url.path, &original) == 0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno)) }
        guard original.st_mode & S_IFMT == S_IFREG else { return 0 }
        let source = try AVAudioFile(forReading:url, commonFormat:.pcmFormatInt16, interleaved:true)
        let format = source.fileFormat
        guard format.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM,
              format.commonFormat == .pcmFormatInt16 || (includingLegacyPCM && format.commonFormat == .pcmFormatFloat32),
              source.length > 0, format.channelCount <= 8, try hasClosedDataChunk(url, length:original.st_size) else { return 0 }

        // Reserve space for essentially incompressible samples, without interfering with a new take.
        let disk = try files.attributesOfFileSystem(forPath:url.deletingLastPathComponent().path)
        let bytesPerFrame = Int64(format.channelCount) * 2
        let reserve: Int64 = 8 * 1024 * 1024
        guard bytesPerFrame > 0, source.length <= (Int64.max - reserve) / bytesPerFrame else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard let free = disk[.systemFreeSize] as? NSNumber, free.int64Value > source.length * bytesPerFrame + reserve else {
            throw CocoaError(.fileWriteOutOfSpace)
        }

        // Foundation supplies a private, disposable directory on the source volume. Interrupted
        // encodes leave the archived path playable and partial outputs out of the meeting library.
        let staging = try files.url(for:.itemReplacementDirectory, in:.userDomainMask, appropriateFor:url, create:true)
        defer { try? files.removeItem(at:staging) }
        let candidate = staging.appendingPathComponent("recording.caf")
        var settings: [String:Any] = [AVFormatIDKey:kAudioFormatAppleLossless, AVSampleRateKey:format.sampleRate,
                                     AVNumberOfChannelsKey:format.channelCount, AVEncoderBitDepthHintKey:16]
        if let layout = format.settings[AVChannelLayoutKey] { settings[AVChannelLayoutKey] = layout }
        let output = try AVAudioFile(forWriting:candidate, settings:settings, commonFormat:.pcmFormatInt16, interleaved:true)
        let digest = try transfer(source, into:output)
        output.close()

        var encoded = stat()
        guard lstat(candidate.path, &encoded) == 0, encoded.st_size > 0, encoded.st_size < original.st_size else { return 0 }
        let checked = try AVAudioFile(forReading:candidate, commonFormat:.pcmFormatInt16, interleaved:true)
        guard checked.length == source.length, checked.fileFormat.sampleRate == format.sampleRate,
              checked.fileFormat.channelCount == format.channelCount,
              try transfer(checked, into:nil) == digest else { throw CocoaError(.fileReadCorruptFile) }
        checked.close()
        source.close()

        let handle = try FileHandle(forWritingTo:candidate)
        defer { try? handle.close() }
        guard copyfile(url.path, candidate.path, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
            throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
        }
        try handle.synchronize()
        var current = stat()
        guard lstat(url.path, &current) == 0, original.st_dev == current.st_dev, original.st_ino == current.st_ino,
              original.st_size == current.st_size, original.st_mtimespec.tv_sec == current.st_mtimespec.tv_sec,
              original.st_mtimespec.tv_nsec == current.st_mtimespec.tv_nsec else { return 0 }
        // RENAME_SWAP requires the source still to exist. Deleting a meeting during compression
        // cannot recreate its recording. A failed swap leaves the original intact.
        guard renamex_np(candidate.path, url.path, UInt32(RENAME_SWAP)) == 0 else {
            if errno == ENOENT { return 0 }
            throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
        }
        return original.st_size - encoded.st_size
    }

    // A live or interrupted CAF has an open-ended data chunk. Keep it playable as PCM:
    // a second instance may still hold its recording descriptor while the microphone is paused.
    private static func hasClosedDataChunk(_ url: URL, length: Int64) throws -> Bool {
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        var offset: Int64 = 8 // CAF file header
        while offset <= length - 12 {
            try file.seek(toOffset:UInt64(offset))
            guard let header = try file.read(upToCount:12), header.count == 12 else { return false }
            let size = header.withUnsafeBytes { Int64(bigEndian:$0.loadUnaligned(fromByteOffset:4, as:Int64.self)) }
            offset += 12
            guard size >= 0, size <= length - offset else { return false }
            if header.starts(with:"data".utf8) { return size >= 4 }
            offset += size
        }
        return false
    }

    private static func transfer(_ input: AVAudioFile, into output: AVAudioFile?) throws -> SHA256.Digest {
        guard let buffer = AVAudioPCMBuffer(pcmFormat:input.processingFormat, frameCapacity:32768) else {
            throw CocoaError(.fileReadUnknown)
        }
        var hash = SHA256()
        var remaining = input.length
        while remaining > 0 {
            let count = AVAudioFrameCount(min(Int64(buffer.frameCapacity), remaining))
            try input.read(into:buffer, frameCount:count)
            let samples = buffer.audioBufferList.pointee.mBuffers
            guard buffer.frameLength > 0, buffer.frameLength <= count, let data = samples.mData else {
                throw CocoaError(.fileReadCorruptFile)
            }
            remaining -= Int64(buffer.frameLength)
            hash.update(bufferPointer:UnsafeRawBufferPointer(start:data, count:Int(samples.mDataByteSize)))
            try output?.write(from:buffer)
        }
        return hash.finalize()
    }
}
