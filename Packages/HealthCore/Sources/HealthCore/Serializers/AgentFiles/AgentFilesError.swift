import Foundation

public enum AgentFilesError: Error, Equatable, Sendable {
    case foreignFile(name: String)
    case unsupportedVersion(name: String, version: String)
    case readFailed(statusCode: Int)
    case listingTruncated
    case undecodableBlob
}

extension AgentFilesError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .foreignFile(let name):
            let folder = name.split(separator: "/").first?.lowercased() == "weekly" ? " The weekly folder name is reserved for Agent files." : ""
            return "Agent files: \(name) in the export folder is not a Pulse Commit file.\(folder) It was left unchanged and this day was not committed. Move or rename it, change Subdir, or turn Agent files off in Destinations - GitHub."
        case .unsupportedVersion(let name, let version):
            return "Agent files: \(name) in the export folder has schema \(version), which this app version does not write. It was left unchanged and this day was not committed. Update Pulse Commit on this iPhone, or turn Agent files off in Destinations - GitHub."
        case .readFailed(let statusCode):
            return "Agent files: GitHub HTTP \(statusCode) while reading the export folder. This day was not committed. Run the export again. If it keeps failing, turn Agent files off to export without them."
        case .listingTruncated:
            return "Agent files: GitHub cut the listing of the export folder short. This day was not committed. Turn Agent files off to export without them."
        case .undecodableBlob:
            return "Agent files: GitHub returned a file this app cannot decode. This day was not committed. Run the export again."
        }
    }
}
