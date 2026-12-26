import Foundation

struct DemuxedAudioFile {
    var data: Data
    var fileExtension: String
    var mimeType: String
}

enum MPEGTSDemuxer {
    static func looksLikeTransportStream(_ data: Data) -> Bool {
        guard data.count >= 188 else { return false }
        if data[0] == 0x47 { return true }
        if data.count >= 192, data[4] == 0x47 { return true }
        return false
    }

    static func demuxAudio(from data: Data) throws -> DemuxedAudioFile {
        if let elementary = demuxUsingTables(data), !elementary.data.isEmpty {
            return elementary
        }
        if let adts = scanADTSFrames(in: data), !adts.isEmpty {
            return DemuxedAudioFile(data: adts, fileExtension: "aac", mimeType: "audio/aac")
        }
        throw SubtitleRuntimeError.audioUnavailable("無法從 HLS TS 片段分離音訊。")
    }

    private static func demuxUsingTables(_ data: Data) -> DemuxedAudioFile? {
        let packets = splitPackets(data)
        guard !packets.isEmpty else { return nil }

        var pmtPID: UInt16?
        var audioPID: UInt16?
        var streamType: UInt8?

        for packet in packets {
            guard let parsed = parsePacket(packet) else { continue }
            if parsed.pid == 0x0000, parsed.payloadStart, let payload = parsed.payload {
                pmtPID = parsePAT(payload) ?? pmtPID
            }
        }

        if let pmtPID {
            for packet in packets {
                guard let parsed = parsePacket(packet), parsed.pid == pmtPID, parsed.payloadStart, let payload = parsed.payload else {
                    continue
                }
                if let found = parsePMT(payload) {
                    audioPID = found.pid
                    streamType = found.streamType
                    break
                }
            }
        }

        guard let audioPID else { return nil }

        var pes = Data()
        for packet in packets {
            guard let parsed = parsePacket(packet), parsed.pid == audioPID, let payload = parsed.payload else {
                continue
            }
            pes.append(payload)
        }
        let elementary = stripPESHeaders(pes)
        guard !elementary.isEmpty else { return nil }

        switch streamType {
        case 0x03, 0x04:
            return DemuxedAudioFile(data: elementary, fileExtension: "mp3", mimeType: "audio/mpeg")
        case 0x11:
            if let adts = scanADTSFrames(in: elementary), !adts.isEmpty {
                return DemuxedAudioFile(data: adts, fileExtension: "aac", mimeType: "audio/aac")
            }
            return DemuxedAudioFile(data: elementary, fileExtension: "aac", mimeType: "audio/aac")
        default:
            if elementary.count >= 2, elementary[0] == 0xFF, (elementary[1] & 0xF0) == 0xF0 {
                return DemuxedAudioFile(data: elementary, fileExtension: "aac", mimeType: "audio/aac")
            }
            if let adts = scanADTSFrames(in: elementary), !adts.isEmpty {
                return DemuxedAudioFile(data: adts, fileExtension: "aac", mimeType: "audio/aac")
            }
            return DemuxedAudioFile(data: elementary, fileExtension: "aac", mimeType: "audio/aac")
        }
    }

    private static func splitPackets(_ data: Data) -> [Data] {
        let packetSize: Int
        if data.count >= 188, data[0] == 0x47 {
            packetSize = 188
        } else if data.count >= 192, data[4] == 0x47 {
            packetSize = 192
        } else if let index = data.firstIndex(of: 0x47) {
            let offset = data.distance(from: data.startIndex, to: index)
            return splitPackets(data.subdata(in: offset..<data.count))
        } else {
            return []
        }

        var packets: [Data] = []
        var offset = 0
        while offset + 188 <= data.count {
            let start = packetSize == 192 ? offset + 4 : offset
            if start + 188 <= data.count, data[start] == 0x47 {
                packets.append(data.subdata(in: start..<(start + 188)))
            }
            offset += packetSize
        }
        return packets
    }

    private static func parsePacket(_ packet: Data) -> (pid: UInt16, payloadStart: Bool, payload: Data?)? {
        guard packet.count == 188, packet[0] == 0x47 else { return nil }
        let payloadStart = (packet[1] & 0x40) != 0
        let pid = (UInt16(packet[1] & 0x1F) << 8) | UInt16(packet[2])
        let adaptation = (packet[3] >> 4) & 0x03
        var offset = 4
        if adaptation == 0x02 || adaptation == 0x03 {
            guard packet.count > 4 else { return nil }
            let length = Int(packet[4])
            offset = 5 + length
        }
        guard adaptation != 0x00, adaptation != 0x02, offset < packet.count else {
            return (pid, payloadStart, nil)
        }
        return (pid, payloadStart, packet.subdata(in: offset..<packet.count))
    }

    private static func parsePAT(_ payload: Data) -> UInt16? {
        let section = psiSection(payload)
        guard section.count >= 12, section[0] == 0x00 else { return nil }
        let sectionLength = Int(((UInt16(section[1]) & 0x0F) << 8) | UInt16(section[2]))
        let end = min(section.count, 3 + sectionLength - 4)
        var offset = 8
        while offset + 4 <= end {
            let program = (UInt16(section[offset]) << 8) | UInt16(section[offset + 1])
            let pid = (UInt16(section[offset + 2] & 0x1F) << 8) | UInt16(section[offset + 3])
            if program != 0 {
                return pid
            }
            offset += 4
        }
        return nil
    }

    private static func parsePMT(_ payload: Data) -> (pid: UInt16, streamType: UInt8)? {
        let section = psiSection(payload)
        guard section.count >= 12, section[0] == 0x02 else { return nil }
        let sectionLength = Int(((UInt16(section[1]) & 0x0F) << 8) | UInt16(section[2]))
        let programInfoLength = Int(((UInt16(section[10]) & 0x0F) << 8) | UInt16(section[11]))
        var offset = 12 + programInfoLength
        let end = min(section.count, 3 + sectionLength - 4)
        while offset + 5 <= end {
            let type = section[offset]
            let pid = (UInt16(section[offset + 1] & 0x1F) << 8) | UInt16(section[offset + 2])
            let esInfoLength = Int(((UInt16(section[offset + 3]) & 0x0F) << 8) | UInt16(section[offset + 4]))
            if type == 0x0F || type == 0x11 || type == 0x03 || type == 0x04 {
                return (pid, type)
            }
            offset += 5 + esInfoLength
        }
        return nil
    }

    private static func psiSection(_ payload: Data) -> Data {
        guard !payload.isEmpty else { return payload }
        let pointer = Int(payload[0])
        let start = 1 + pointer
        guard start < payload.count else { return payload }
        return payload.subdata(in: start..<payload.count)
    }

    private static func stripPESHeaders(_ data: Data) -> Data {
        var output = Data()
        var offset = 0
        let bytes = [UInt8](data)
        while offset + 6 <= bytes.count {
            if bytes[offset] == 0x00, bytes[offset + 1] == 0x00, bytes[offset + 2] == 0x01 {
                guard offset + 9 <= bytes.count else { break }
                let headerLength = Int(bytes[offset + 8])
                let payloadStart = offset + 9 + headerLength
                var next = payloadStart
                while next + 3 < bytes.count {
                    if bytes[next] == 0x00, bytes[next + 1] == 0x00, bytes[next + 2] == 0x01 {
                        break
                    }
                    next += 1
                }
                if payloadStart < bytes.count {
                    let end = min(next, bytes.count)
                    if payloadStart < end {
                        output.append(contentsOf: bytes[payloadStart..<end])
                    }
                }
                offset = next
            } else {
                offset += 1
            }
        }
        return output
    }

    private static func scanADTSFrames(in data: Data) -> Data? {
        let bytes = [UInt8](data)
        var output = Data()
        var index = 0
        while index + 7 <= bytes.count {
            if bytes[index] == 0xFF, (bytes[index + 1] & 0xF0) == 0xF0 {
                let frameLength = (Int(bytes[index + 3] & 0x03) << 11)
                    | (Int(bytes[index + 4]) << 3)
                    | (Int(bytes[index + 5] & 0xE0) >> 5)
                if frameLength >= 7, index + frameLength <= bytes.count {
                    output.append(contentsOf: bytes[index..<(index + frameLength)])
                    index += frameLength
                    continue
                }
            }
            index += 1
        }
        return output.isEmpty ? nil : output
    }
}
