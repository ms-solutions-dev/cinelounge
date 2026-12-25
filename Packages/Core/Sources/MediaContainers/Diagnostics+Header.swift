import Core
import Foundation

extension Diagnostics {

    /// The two lines in the profile sheet that only the TV knows.
    ///
    /// **The switches belong in the header** (F-009, 2026-09-03): the viewer
    /// switched engine and decoder between two channels, and which finding belonged to
    /// which state could only be reconstructed from the switch lines in
    /// between.
    static var playbackLines: [String] {
        [
            "Live engine: \(LiveEngineChoice.load(from: SecureStore()).rawValue), "
                + "own decoder: \(HardwareVideoDecoder.enabled ? "on" : "off")",
            "iCloud environment: \(icloudEnvironment ?? "unknown")",
        ]
    }

    /// The profile sheet including engine and decoder — see ``reportHeader(extras:)``.
    public static func reportHeader() -> [String] {
        reportHeader(extras: playbackLines)
    }

    /// The state marker including engine and decoder — see ``noteLaunch(extras:)``.
    public static func noteLaunch() {
        noteLaunch(extras: playbackLines)
    }
}
