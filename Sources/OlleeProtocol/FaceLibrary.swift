import Foundation

/// Finds a face's source, wherever it happens to live.
///
/// The catalogue records repo-relative paths like `Faces/CoinFlip.js`, which
/// do not exist inside an app bundle. The app supplies a resolver that maps a
/// catalogue path to real bytes; tests supply one backed by a dictionary.
public protocol FaceSourceResolver: Sendable {
    /// The source for a bundled face, or nil if it is not present.
    func source(at path: String) throws -> String?
}

/// Resolves bundled faces from a directory on disk.
public struct DirectoryFaceResolver: FaceSourceResolver {
    // A path rather than a URL: URL is not Sendable on every platform, and
    // this type has to cross actor boundaries.
    private let rootPath: String

    public init(root: URL) {
        self.rootPath = root.path
    }

    public init(rootPath: String) {
        self.rootPath = rootPath
    }

    public func source(at path: String) throws -> String? {
        let url = URL(fileURLWithPath: rootPath).appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try String(contentsOf: url, encoding: .utf8)
    }
}

/// Resolves faces that were flattened into a bundle, where `Faces/a/b.js`
/// becomes just `b.js`. App bundles do not keep source directory structure.
public struct FlatFaceResolver: FaceSourceResolver {
    private let files: [String: String]

    /// - Parameter files: file name (`CoinFlip.js`) to source.
    public init(files: [String: String]) {
        self.files = files
    }

    public func source(at path: String) throws -> String? {
        files[(path as NSString).lastPathComponent]
    }
}

public enum FaceLibraryError: Error, Equatable {
    case notBundled(id: String)
    case missingSource(id: String, path: String)
    case tooLarge(id: String, bytes: Int)
}

/// Produces the script to install: the right source, with the user's settings
/// applied, checked against the watch's size limit.
public struct FaceLibrary {
    private let resolver: FaceSourceResolver
    private let customizer = FaceCustomizer()

    public init(resolver: FaceSourceResolver) {
        self.resolver = resolver
    }

    /// Faces this build can install without fetching anything.
    public var installableOffline: [FaceDefinition] {
        Catalogue.all.filter(\.isRedistributable)
    }

    public func source(for face: FaceDefinition) throws -> String {
        guard case let .bundled(path) = face.source else {
            throw FaceLibraryError.notBundled(id: face.id)
        }
        guard let text = try resolver.source(at: path) else {
            throw FaceLibraryError.missingSource(id: face.id, path: path)
        }
        return text
    }

    /// The script to send, with settings applied and comments stripped if it
    /// would not otherwise fit.
    public func script(
        for face: FaceDefinition,
        values: [String: FaceValue] = [:],
        limit: Int = FaceLimits.maxScriptBytes
    ) throws -> String {
        let original = try source(for: face)
        let customised = try customizer.apply(values, to: original, for: face)
        if customised.utf8.count <= limit { return customised }

        let stripped = FaceLibrary.stripComments(customised)
        guard stripped.utf8.count <= limit else {
            throw FaceLibraryError.tooLarge(id: face.id, bytes: stripped.utf8.count)
        }
        return stripped
    }

    /// Checks every bundled face resolves and fits. Worth running at launch in
    /// debug: it catches a face left out of the bundle.
    public func validateBundle() -> [FaceLibraryError] {
        installableOffline.compactMap { face in
            do {
                _ = try script(for: face)
                return nil
            } catch let error as FaceLibraryError {
                return error
            } catch {
                return .missingSource(id: face.id, path: "\(error)")
            }
        }
    }

    /// Drops `//` comments and blank lines, leaving string literals alone.
    ///
    /// Not a minifier — the emulator's Terser is authoritative — but enough to
    /// bring a commented source under the limit.
    public static func stripComments(_ source: String) -> String {
        var out: [String] = []
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            var result = ""
            var quote: Character?
            var index = line.startIndex
            while index < line.endIndex {
                let character = line[index]
                if let open = quote {
                    result.append(character)
                    if character == "\\", line.index(after: index) < line.endIndex {
                        result.append(line[line.index(after: index)])
                        index = line.index(index, offsetBy: 2)
                        continue
                    }
                    if character == open { quote = nil }
                } else if character == "\"" || character == "'" {
                    quote = character
                    result.append(character)
                } else if character == "/",
                          line.index(after: index) < line.endIndex,
                          line[line.index(after: index)] == "/" {
                    break
                } else {
                    result.append(character)
                }
                index = line.index(after: index)
            }
            let trimmed = result.replacingOccurrences(
                of: "\\s+$", with: "", options: .regularExpression
            )
            if !trimmed.trimmingCharacters(in: .whitespaces).isEmpty { out.append(trimmed) }
        }
        return out.joined(separator: "\n") + "\n"
    }
}
