import Foundation

/// A value for one face setting.
public enum FaceValue: Equatable {
    case integer(Int)
    case decimal(Double)
    case boolean(Bool)
    case text(String)

    /// How the value is written into JavaScript source.
    public var sourceLiteral: String {
        switch self {
        case let .integer(n): return String(n)
        case let .decimal(d): return String(d)
        case let .boolean(b): return b ? "true" : "false"
        case let .text(s): return s
        }
    }
}

/// An exact string in a face's source, and what to replace it with.
///
/// Settings are applied by rewriting the script before it is installed,
/// because none of these faces has a runtime settings channel — a Forge face
/// only receives bytes if it was written to listen for them.
///
/// `find` must occur exactly once. If an upstream face changes and the anchor
/// no longer matches, customisation fails loudly rather than installing a
/// script with the wrong settings.
public struct SourcePatch: Equatable {
    /// Text to find, copied from the face's source.
    public let find: String
    /// Replacement, with `{value}` standing in for the setting.
    public let template: String

    public init(find: String, template: String) {
        self.find = find
        self.template = template
    }

    public func applied(_ value: FaceValue) -> String {
        template.replacingOccurrences(of: "{value}", with: value.sourceLiteral)
    }
}

/// One tunable setting on a face.
public struct FaceParameter {
    public enum Kind {
        case integer(range: ClosedRange<Int>, unit: String?)
        case decimal(range: ClosedRange<Double>, unit: String?)
        case boolean
        /// Fixed options, each with a label for the UI.
        case choice(options: [(label: String, value: FaceValue)])
    }

    public let key: String
    public let title: String
    public let help: String
    public let kind: Kind
    public let defaultValue: FaceValue
    /// How this setting reaches the watch. `nil` means it is applied at
    /// runtime over BLE rather than by rewriting the script.
    public let patch: SourcePatch?

    public init(
        key: String,
        title: String,
        help: String,
        kind: Kind,
        defaultValue: FaceValue,
        patch: SourcePatch?
    ) {
        self.key = key
        self.title = title
        self.help = help
        self.kind = kind
        self.defaultValue = defaultValue
        self.patch = patch
    }

    /// Clamp a value into this parameter's range, and reject a mistyped one.
    public func normalised(_ value: FaceValue) -> FaceValue {
        switch (kind, value) {
        case let (.integer(range, _), .integer(n)):
            return .integer(min(range.upperBound, max(range.lowerBound, n)))
        case let (.decimal(range, _), .decimal(d)):
            return .decimal(min(range.upperBound, max(range.lowerBound, d)))
        case (.boolean, .boolean):
            return value
        case let (.choice(options), _):
            return options.contains(where: { $0.value == value }) ? value : defaultValue
        default:
            return defaultValue
        }
    }
}

/// Where a face's source comes from.
public enum FaceSource: Equatable {
    /// Shipped with Cobwebs, at this path relative to the repository root.
    case bundled(path: String)
    /// Fetched from its own repository, because its licence does not let us
    /// redistribute it.
    case upstream(repository: String, path: String)
}

/// A face Cobwebs can install, with its settings.
public struct FaceDefinition {
    public let id: String
    public let name: String
    public let summary: String
    public let author: String
    public let repository: String
    /// SPDX identifier, or nil where the project states no licence.
    public let license: String?
    public let source: FaceSource
    public let parameters: [FaceParameter]
    /// Things worth telling the user before they install it.
    public let notes: [String]

    public init(
        id: String,
        name: String,
        summary: String,
        author: String,
        repository: String,
        license: String?,
        source: FaceSource,
        parameters: [FaceParameter],
        notes: [String] = []
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.author = author
        self.repository = repository
        self.license = license
        self.source = source
        self.parameters = parameters
        self.notes = notes
    }

    /// Defaults for every parameter, as a starting point for a settings screen.
    public var defaultValues: [String: FaceValue] {
        Dictionary(uniqueKeysWithValues: parameters.map { ($0.key, $0.defaultValue) })
    }

    /// True where the face can be redistributed, so Cobwebs may ship its source.
    public var isRedistributable: Bool {
        if case .bundled = source { return true }
        return false
    }
}

public enum FaceCustomizerError: Error, Equatable {
    /// The anchor text is not in the source: the face has changed upstream.
    case anchorMissing(parameter: String, find: String)
    /// The anchor appears more than once, so patching would be ambiguous.
    case anchorAmbiguous(parameter: String, find: String, count: Int)
    case unknownParameter(String)
}

/// Rewrites a face's source to apply the user's settings.
public struct FaceCustomizer {
    public init() {}

    /// Apply `values` to `source`. Parameters with no patch are skipped —
    /// those are pushed over BLE at runtime instead.
    public func apply(
        _ values: [String: FaceValue],
        to source: String,
        for face: FaceDefinition
    ) throws -> String {
        for key in values.keys where !face.parameters.contains(where: { $0.key == key }) {
            throw FaceCustomizerError.unknownParameter(key)
        }

        var out = source
        for parameter in face.parameters {
            guard let patch = parameter.patch else { continue }
            let value = parameter.normalised(values[parameter.key] ?? parameter.defaultValue)

            let occurrences = out.components(separatedBy: patch.find).count - 1
            guard occurrences > 0 else {
                throw FaceCustomizerError.anchorMissing(parameter: parameter.key, find: patch.find)
            }
            guard occurrences == 1 else {
                throw FaceCustomizerError.anchorAmbiguous(
                    parameter: parameter.key, find: patch.find, count: occurrences
                )
            }
            out = out.replacingOccurrences(of: patch.find, with: patch.applied(value))
        }
        return out
    }

    /// Check every anchor resolves against this source, without rewriting it.
    /// Worth running after refreshing an upstream face.
    public func validate(_ face: FaceDefinition, against source: String) -> [FaceCustomizerError] {
        face.parameters.compactMap { parameter in
            guard let patch = parameter.patch else { return nil }
            let count = source.components(separatedBy: patch.find).count - 1
            if count == 0 {
                return .anchorMissing(parameter: parameter.key, find: patch.find)
            }
            if count > 1 {
                return .anchorAmbiguous(parameter: parameter.key, find: patch.find, count: count)
            }
            return nil
        }
    }
}
