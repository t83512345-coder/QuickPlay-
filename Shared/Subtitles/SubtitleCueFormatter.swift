import Foundation
import Speech

enum SubtitleCueFormatter {
    static let maxCharacters = 48
    static let maxWords = 16
    static let pauseGap: TimeInterval = 0.65

    static func sentences(from text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var pieces: [String] = []
        var current = ""
        for character in trimmed {
            current.append(character)
            if isSentenceEnd(character) {
                let sentence = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sentence.isEmpty {
                    pieces.append(contentsOf: splitLongCue(sentence))
                }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            pieces.append(contentsOf: splitLongCue(tail))
        }
        return pieces.isEmpty ? [trimmedCue(trimmed)] : pieces
    }

    static func latestCue(from text: String) -> String {
        sentences(from: text).last.map(trimmedCue) ?? ""
    }

    static func trimmedCue(_ text: String) -> String {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }

        let words = cleaned.split(whereSeparator: { $0.isWhitespace })
        if words.count > maxWords {
            return words.suffix(maxWords).joined(separator: " ")
        }
        if cleaned.count > maxCharacters {
            let start = cleaned.index(cleaned.endIndex, offsetBy: -maxCharacters)
            return String(cleaned[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned
    }

    static func latestActiveCue(from transcription: SFTranscription) -> String {
        let segments = transcription.segments
        guard !segments.isEmpty else {
            return latestCue(from: transcription.formattedString)
        }

        var groups: [[SFTranscriptionSegment]] = [[]]
        for (index, segment) in segments.enumerated() {
            if index > 0 {
                let previous = segments[index - 1]
                let gap = segment.timestamp - (previous.timestamp + previous.duration)
                if gap >= pauseGap || endsWithSentencePunctuation(previous.substring) {
                    groups.append([])
                }
            }
            groups[groups.count - 1].append(segment)
        }

        let latest = groups.last ?? []
        let joined = joinSegments(latest.map(\.substring))
        return trimmedCue(joined)
    }

    static func joinSegments(_ parts: [String]) -> String {
        var result = ""
        for part in parts {
            let piece = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            if result.isEmpty {
                result = piece
                continue
            }
            if needsSpace(between: result, and: piece) {
                result.append(" ")
            }
            result.append(piece)
        }
        return result
    }

    private static func splitLongCue(_ text: String) -> [String] {
        guard text.count > 50 else { return [trimmedCue(text)] }
        var pieces: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if character == "," || character == "，" || character == "、" {
                let clause = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if clause.count >= 12 {
                    pieces.append(trimmedCue(clause))
                    current = ""
                }
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            pieces.append(trimmedCue(tail))
        }
        return pieces.isEmpty ? [trimmedCue(text)] : pieces
    }

    private static func isSentenceEnd(_ character: Character) -> Bool {
        ".?!。？！".contains(character)
    }

    private static func endsWithSentencePunctuation(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return isSentenceEnd(last)
    }

    private static func needsSpace(between left: String, and right: String) -> Bool {
        guard let last = left.last, let first = right.first else { return false }
        if last.isWhitespace || first.isWhitespace { return false }
        if isCJK(last) || isCJK(first) { return false }
        if last.isPunctuation { return false }
        return true
    }

    private static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || (0x3040...0x30FF).contains(scalar.value)
        }
    }
}
