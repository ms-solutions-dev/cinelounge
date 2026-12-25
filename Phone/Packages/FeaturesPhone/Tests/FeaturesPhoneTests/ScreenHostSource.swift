import SourceProbe

extension SourceText {
    /// The two switches of the shell — views and sheets — as one text.
    static func screenHosts() throws -> String {
        try readType("ScreenHost", in: .featuresPhone) + "\n" + read("SheetHost.swift", in: .featuresPhone)
    }
}
