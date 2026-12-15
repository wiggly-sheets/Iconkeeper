import Foundation

public struct AppRecord: Sendable, Identifiable, Equatable {
    public var id: String { path }
    public let name: String
    public let bundleIdentifier: String
    public let path: String

    public init(name: String, bundleIdentifier: String, path: String) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.path = path
    }
}