import Foundation

/// Keep the old destination intact until the encoder finishes, including across cancellation.
struct MediaExport {
    let destination: URL
    let staging: URL

    init(to url: URL, extension required: String) throws {
        guard url.pathExtension.lowercased() == required else {
            throw RenderFailure("Choose a .\(required) output file.")
        }
        let directory = url.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw RenderFailure("Output directory does not exist: \(directory.path)")
        }
        destination = url
        staging = directory.appendingPathComponent(".palawan-\(UUID().uuidString).\(required)")
    }

    func publish() throws {
        try Task.checkCancellation()
        guard rename(staging.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func cleanUp() { try? FileManager.default.removeItem(at: staging) }
}
