import Foundation

/// The King's working folder: the one place SENAPATI may change files.
struct Workspace: Sendable, Equatable {
    var url: URL

    var path: String { url.path }

    enum Problem: Error, CustomStringConvertible, Equatable {
        case missing(String)
        case notAFolder(String)
        case notWritable(String)

        var description: String {
            switch self {
            case .missing(let path): "The folder \(path) does not exist."
            case .notAFolder(let path): "\(path) is a file, not a folder."
            case .notWritable(let path): "The folder \(path) cannot be written to."
            }
        }
    }

    /// Checks that `path` is a folder work can happen in.
    ///
    /// The path is made canonical with `realpath`, so one folder reached two
    /// ways is one workspace with one conversation. (`URL.resolvingSymlinksInPath`
    /// is not used: it rewrites `/private/var` to `/var`, which is not canonical.)
    static func validated(path: String) throws -> Workspace {
        let expanded = (path as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory) else {
            throw Problem.missing(expanded)
        }
        guard isDirectory.boolValue else { throw Problem.notAFolder(expanded) }
        guard let canonical = realpath(expanded, nil) else { throw Problem.missing(expanded) }
        defer { free(canonical) }
        let resolved = URL(fileURLWithPath: String(cString: canonical))
        guard FileManager.default.isWritableFile(atPath: resolved.path) else {
            throw Problem.notWritable(resolved.path)
        }
        return Workspace(url: resolved)
    }
}
