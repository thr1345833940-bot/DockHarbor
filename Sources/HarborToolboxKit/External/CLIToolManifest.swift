import Foundation

public struct CLIToolManifest: Codable, Equatable, Identifiable, Sendable {
    public enum Lifecycle: String, Codable, CaseIterable, Sendable { case oneshot, service, pty }
    public enum OutputMode: String, Codable, CaseIterable, Sendable { case drawer, toast, clipboard }
    public enum RestartPolicy: String, Codable, CaseIterable, Sendable { case never, onFailure }

    public struct Parameter: Codable, Equatable, Identifiable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Sendable { case text, select, toggle, path }
        public var id: String
        public var title: String
        public var kind: Kind
        public var defaultValue: String?
        public var options: [String]?
        public var argument: String?
        public init(id: String, title: String, kind: Kind, defaultValue: String? = nil,
                    options: [String]? = nil, argument: String? = nil) {
            self.id = id; self.title = title; self.kind = kind
            self.defaultValue = defaultValue; self.options = options; self.argument = argument
        }
    }

    public var schemaVersion = 1
    public var id: String
    public var title: String
    public var icon = "terminal"
    public var lifecycle: Lifecycle = .oneshot
    public var executable: String
    public var args: [String] = []
    public var persistence = "tiedToApp"
    public var readyPattern: String?
    public var outputMode: OutputMode = .drawer
    public var workingDirectory: String?
    public var environment: [String: String] = [:]
    public var timeout: Double = 30
    public var restartPolicy: RestartPolicy = .never
    public var parameters: [Parameter] = []

    public init(id: String = UUID().uuidString.lowercased(), title: String = "", executable: String = "") {
        self.id = id; self.title = title; self.executable = executable
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, id, title, icon, lifecycle, executable, args, persistence, readyPattern
        case outputMode, workingDirectory, environment, timeout, restartPolicy, parameters
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id),
                  title: try c.decode(String.self, forKey: .title),
                  executable: try c.decode(String.self, forKey: .executable))
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? icon
        lifecycle = try c.decodeIfPresent(Lifecycle.self, forKey: .lifecycle) ?? lifecycle
        args = try c.decodeIfPresent([String].self, forKey: .args) ?? []
        persistence = try c.decodeIfPresent(String.self, forKey: .persistence) ?? persistence
        readyPattern = try c.decodeIfPresent(String.self, forKey: .readyPattern)
        outputMode = try c.decodeIfPresent(OutputMode.self, forKey: .outputMode) ?? outputMode
        workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory)
        environment = try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        timeout = try c.decodeIfPresent(Double.self, forKey: .timeout) ?? timeout
        restartPolicy = try c.decodeIfPresent(RestartPolicy.self, forKey: .restartPolicy) ?? .never
        parameters = try c.decodeIfPresent([Parameter].self, forKey: .parameters) ?? []
        try validate()
    }

    public func validate() throws {
        guard schemaVersion == 1, Self.validID(id), !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !executable.isEmpty, persistence == "tiedToApp", timeout.isFinite, timeout > 0, timeout <= 86_400,
              parameters.count <= 4, Set(parameters.map(\.id)).count == parameters.count,
              parameters.allSatisfy({ Self.validID($0.id) && !$0.title.isEmpty
                  && ($0.kind != .select || !($0.options ?? []).isEmpty) }),
              ([executable, workingDirectory ?? ""] + args + Array(environment.keys) + Array(environment.values))
                .allSatisfy({ !$0.contains("\0") }),
              environment.keys.allSatisfy({ !$0.isEmpty && !$0.contains("=") }),
              (readyPattern?.utf8.count ?? 0) <= 4096 else {
            throw ToolboxError.invalidManifest
        }
    }

    static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 128 && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    /// Parameters become individual argv elements. No shell interpolation takes place.
    public func arguments(values: [String: String]) -> [String] {
        var result = args
        for parameter in parameters {
            let value = values[parameter.id] ?? parameter.defaultValue ?? ""
            if parameter.kind == .toggle {
                if value == "true", let flag = parameter.argument, !flag.isEmpty { result.append(flag) }
            } else if !value.isEmpty {
                if let flag = parameter.argument, !flag.isEmpty { result.append(flag) }
                result.append(value)
            }
        }
        return result
    }
}

enum ToolboxError: Error, LocalizedError {
    case invalidManifest, executableMissing, spawn(Int32), invalidDirectory, writeFailed
    var errorDescription: String? {
        switch self {
        case .invalidManifest: String(localized: "Invalid tool configuration")
        case .executableMissing: String(localized: "Executable not found")
        case .spawn(let number): String(cString: strerror(number))
        case .invalidDirectory: String(localized: "Invalid working directory")
        case .writeFailed: String(localized: "Could not save tool configuration")
        }
    }
}
