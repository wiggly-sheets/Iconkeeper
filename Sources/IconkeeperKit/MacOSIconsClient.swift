import Foundation

public enum MacOSIconsError: LocalizedError {
    case server(String)
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .server(let message): message
        case .badResponse: "Unexpected response from macosicons.com."
        }
    }
}

public struct MacOSIconsHit: Sendable, Identifiable {
    public var id: String { icnsUrl.isEmpty ? lowResPngUrl : icnsUrl }
    public var appName: String
    public var lowResPngUrl: String
    public var icnsUrl: String
    public var credit: String?
    public var creditUrl: String?

    public init(appName: String, lowResPngUrl: String, icnsUrl: String,
                credit: String? = nil, creditUrl: String? = nil) {
        self.appName = appName
        self.lowResPngUrl = lowResPngUrl
        self.icnsUrl = icnsUrl
        self.credit = credit
        self.creditUrl = creditUrl
    }
}

extension MacOSIconsHit: Decodable {
    private enum CodingKeys: String, CodingKey {
        case appName, lowResPngUrl, icnsUrl, credit, creditUrl
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        appName = try container.decodeIfPresent(String.self, forKey: .appName) ?? ""
        lowResPngUrl = try container.decodeIfPresent(String.self, forKey: .lowResPngUrl) ?? ""
        icnsUrl = try container.decodeIfPresent(String.self, forKey: .icnsUrl) ?? ""
        credit = try container.decodeIfPresent(String.self, forKey: .credit)
        creditUrl = try container.decodeIfPresent(String.self, forKey: .creditUrl)
    }
}

/// Client for POST https://api.macosicons.com/api/search (header x-api-key).
public struct MacOSIconsClient: Sendable {
    public var apiKey: String
    public var searchURL = URL(string: "https://api.macosicons.com/api/search")!

    public init(apiKey: String) {
        self.apiKey = apiKey
    }

    private struct SearchResponse: Decodable {
        var hits: [MacOSIconsHit]
        var message: String?
    }

    public static func makeRequestBody(query: String) -> Data {
        let body: [String: Any] = [
            "query": query,
            "searchOptions": [
                "hitsPerPage": 20,
                "page": 1,
                "offset": 0,
                "filters": [String](),
                "sort": ["downloads:desc"],
            ],
        ]
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
    }

    public func search(query: String) async throws -> [MacOSIconsHit] {
        var request = URLRequest(url: searchURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.httpBody = Self.makeRequestBody(query: query)
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
            throw MacOSIconsError.server(message ?? "macosicons.com returned HTTP \(http.statusCode).")
        }
        guard let decoded = try? JSONDecoder().decode(SearchResponse.self, from: data) else {
            throw MacOSIconsError.badResponse
        }
        return decoded.hits
    }

    /// Downloads the best icon file (icns preferred) to a temp file. Caller deletes it.
    public func downloadIcon(_ hit: MacOSIconsHit) async throws -> URL {
        for candidate in [hit.icnsUrl, hit.lowResPngUrl] where !candidate.isEmpty {
            guard let url = URL(string: candidate) else { continue }
            let (data, _) = try await URLSession.shared.data(from: url)
            guard !data.isEmpty else { continue }
            let ext = url.pathExtension.isEmpty ? "icns" : url.pathExtension
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("iconkeeper-download-\(UUID().uuidString).\(ext)")
            try data.write(to: destination)
            return destination
        }
        throw MacOSIconsError.server("Icon has no downloadable file.")
    }
}