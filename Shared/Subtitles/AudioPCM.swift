import AVFoundation
import Foundation

enum AudioPCM {
    static let whisperSampleRate: Double = 16_000

    static func copyBuffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else {
            return nil
        }
        copy.frameLength = source.frameLength
        let srcList = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
        let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for index in 0..<min(srcList.count, dstList.count) {
            let bytes = min(Int(srcList[index].mDataByteSize), Int(dstList[index].mDataByteSize))
            if let src = srcList[index].mData, let dst = dstList[index].mData, bytes > 0 {
                memcpy(dst, src, bytes)
            }
            dstList[index].mDataByteSize = UInt32(bytes)
        }
        return copy
    }

    static func makePCMBuffer(
        from bufferList: UnsafeMutablePointer<AudioBufferList>,
        format: AudioStreamBasicDescription,
        frames: CMItemCount
    ) -> AVAudioPCMBuffer? {
        var asbd = format
        guard let avFormat = AVAudioFormat(streamDescription: &asbd) else { return nil }
        let frameCount = AVAudioFrameCount(max(frames, 0))
        guard frameCount > 0,
              let pcm = AVAudioPCMBuffer(pcmFormat: avFormat, frameCapacity: frameCount) else {
            return nil
        }
        pcm.frameLength = frameCount

        let source = UnsafeMutableAudioBufferListPointer(bufferList)
        let destination = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)
        for index in 0..<min(source.count, destination.count) {
            let bytes = min(Int(source[index].mDataByteSize), Int(destination[index].mDataByteSize))
            if let src = source[index].mData, let dst = destination[index].mData, bytes > 0 {
                memcpy(dst, src, bytes)
            }
            destination[index].mDataByteSize = UInt32(bytes)
        }
        return pcm
    }

    static func convertToWhisperPCM(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: whisperSampleRate,
            channels: 1,
            interleaved: true
        ) else {
            return nil
        }

        if buffer.format.sampleRate == whisperSampleRate,
           buffer.format.channelCount == 1,
           buffer.format.commonFormat == .pcmFormatInt16 {
            return copyBuffer(buffer)
        }

        guard let converter = AVAudioConverter(from: buffer.format, to: targetFormat) else {
            return nil
        }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up) + 32)
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: max(capacity, 1)) else {
            return nil
        }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard status != .error, output.frameLength > 0 else { return nil }
        return output
    }

    static func convertToWhisperFloat32(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: whisperSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            return nil
        }

        if buffer.format.sampleRate == whisperSampleRate,
           buffer.format.channelCount == 1,
           buffer.format.commonFormat == .pcmFormatFloat32 {
            return copyBuffer(buffer)
        }

        guard let converter = AVAudioConverter(from: buffer.format, to: targetFormat) else {
            return nil
        }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up) + 32)
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: max(capacity, 1)) else {
            return nil
        }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard status != .error, output.frameLength > 0 else { return nil }
        return output
    }

    static func wavData(fromInt16Mono buffer: AVAudioPCMBuffer) -> Data? {
        guard let channel = buffer.int16ChannelData else { return nil }
        let frameCount = Int(buffer.frameLength)
        let dataSize = frameCount * MemoryLayout<Int16>.size
        var data = Data()
        data.reserveCapacity(44 + dataSize)

        func appendASCII(_ string: String) {
            data.append(contentsOf: string.utf8)
        }
        func appendUInt16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendUInt32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }

        let sampleRate = UInt32(buffer.format.sampleRate.rounded())
        appendASCII("RIFF")
        appendUInt32(UInt32(36 + dataSize))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendUInt32(16)
        appendUInt16(1)
        appendUInt16(1)
        appendUInt32(sampleRate)
        appendUInt32(sampleRate * 2)
        appendUInt16(2)
        appendUInt16(16)
        appendASCII("data")
        appendUInt32(UInt32(dataSize))
        channel[0].withMemoryRebound(to: UInt8.self, capacity: dataSize) { pointer in
            data.append(pointer, count: dataSize)
        }
        return data
    }

    static func append(_ buffer: AVAudioPCMBuffer, onto existing: AVAudioPCMBuffer?) -> AVAudioPCMBuffer? {
        guard let converted = convertToWhisperPCM(buffer) else { return existing }
        guard let existing else { return copyBuffer(converted) }

        let total = existing.frameLength + converted.frameLength
        guard let merged = AVAudioPCMBuffer(pcmFormat: existing.format, frameCapacity: total) else {
            return existing
        }
        merged.frameLength = total
        guard let dst = merged.int16ChannelData?[0],
              let left = existing.int16ChannelData?[0],
              let right = converted.int16ChannelData?[0] else {
            return existing
        }
        memcpy(dst, left, Int(existing.frameLength) * MemoryLayout<Int16>.size)
        memcpy(dst.advanced(by: Int(existing.frameLength)), right, Int(converted.frameLength) * MemoryLayout<Int16>.size)
        return merged
    }

    static func slice(_ buffer: AVAudioPCMBuffer, maxFrames: AVAudioFrameCount) -> (head: AVAudioPCMBuffer, tail: AVAudioPCMBuffer?)? {
        guard buffer.frameLength > maxFrames,
              let format = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: buffer.format.sampleRate,
                channels: 1,
                interleaved: true
              ),
              let source = buffer.int16ChannelData?[0] else {
            return (buffer, nil)
        }

        guard let head = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: maxFrames) else { return nil }
        head.frameLength = maxFrames
        memcpy(head.int16ChannelData![0], source, Int(maxFrames) * MemoryLayout<Int16>.size)

        let remain = buffer.frameLength - maxFrames
        var tail: AVAudioPCMBuffer?
        if remain > 0, let rest = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: remain) {
            rest.frameLength = remain
            memcpy(rest.int16ChannelData![0], source.advanced(by: Int(maxFrames)), Int(remain) * MemoryLayout<Int16>.size)
            tail = rest
        }
        return (head, tail)
    }
}
