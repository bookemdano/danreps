import Foundation

class ApiService {
    static let shared = ApiService()

    private static let prodURL = "https://danreps.vercel.app"
    private static let baseURLKey = "ApiBaseURL"

    // The user ID goes in as a proper query item: pasted straight into the string, an ID with a
    // space or other odd character made URL(string:) return nil and the force unwrap crashed.
    private func dataURL(userId: String) throws -> URL {
        guard var parts = URLComponents(string: "\(ApiService.prodURL)/api/data") else {
            throw ApiError.badURL
        }
        parts.queryItems = [URLQueryItem(name: "userId", value: userId)]
        guard let url = parts.url else { throw ApiError.badURL }
        return url
    }

    func read(userId: String) async throws -> String {
        var request = URLRequest(url: try dataURL(userId: userId))
        request.httpMethod = "GET"
        request.setValue(userId, forHTTPHeaderField: "X-API-Key")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else { throw ApiError.badResponse }
        if httpResponse.statusCode == 404 {
            // Only the API's own "no file for this user" counts as a new user. A 404 from the
            // host (a broken deploy, a wrong path) must not look like "no data yet", or the app
            // would start from the defaults and save them over the real history.
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], obj["error"] != nil {
                throw ApiError.notFound
            }
            throw ApiError.httpError(statusCode: 404)
        }
        if httpResponse.statusCode != 200 {
            throw ApiError.httpError(statusCode: httpResponse.statusCode)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    func write(userId: String, json: String) async throws {
        var request = URLRequest(url: try dataURL(userId: userId))
        request.httpMethod = "PUT"
        request.setValue(userId, forHTTPHeaderField: "X-API-Key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = json.data(using: .utf8)

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else { throw ApiError.badResponse }
        if httpResponse.statusCode != 200 {
            throw ApiError.httpError(statusCode: httpResponse.statusCode)
        }
    }

    enum ApiError: Error, LocalizedError {
        case httpError(statusCode: Int)
        case notFound       // the API says there is no file for this user yet
        case emptyBody
        case badURL
        case badResponse

        var errorDescription: String? {
            switch self {
            case .notFound:
                return "No saved data for this user"
            case .emptyBody:
                return "The server sent an empty answer"
            case .badURL:
                return "Bad API address"
            case .badResponse:
                return "Unexpected answer from the server"
            case .httpError(let statusCode):
                return "API request failed with status \(statusCode)"
            }
        }
    }
}
