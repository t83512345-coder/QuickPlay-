import Foundation

enum TimeFormatting {
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.towardZero))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    static func signedDelta(_ seconds: Double) -> String {
        let sign = seconds >= 0 ? "+" : "-"
        let absolute = abs(seconds)
        let total = Int(absolute.rounded(.towardZero))
        let minutes = total / 60
        let secs = total % 60
        return String(format: "%@%02d:%02d", sign, minutes, secs)
    }
}
