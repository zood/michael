import Foundation

/// OscarError reports a failed request to oscar.
nonisolated enum OscarError: Error {
    /// The request didn't reach the server or the response didn't arrive.
    case network(URLError)
    /// The server answered with a non-2xx status. error is nil when the body
    /// wasn't oscar's error JSON.
    case server(status: Int, error: OscarErrorResponse?)
    /// The response body didn't match the expected format.
    case invalidResponse(String)

    /// Code returns oscar's error_code, or nil for errors that didn't come
    /// with one.
    var code: Int? {
        if case .server(_, let error) = self {
            if let error = error {
                return error.code
            }
        }
        return nil
    }
}

/// A ServerConfig says which oscar server to talk to and with which
/// URLSession. Tests use a session that answers requests locally.
nonisolated struct ServerConfig {
    var baseURL: URL            // ends with the API version, "/1/"
    var socketURL: URL
    var session: URLSession

    static let production = ServerConfig(
        baseURL: URL(string: "https://api.zood.xyz/1/")!,
        socketURL: URL(string: "wss://api.zood.xyz/1/sockets")!,
        session: makeSession(configuration: URLSessionConfiguration.default))

    /// MakeSession returns a URLSession with the timeouts the app uses.
    static func makeSession(configuration: URLSessionConfiguration) -> URLSession {
        configuration.timeoutIntervalForRequest = 20
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }
}

/// OscarClient sends requests to oscar, the Zood API server.
///
/// Requests that need a signed-in user send accessToken in the
/// X-Oscar-Access-Token header.
nonisolated struct OscarClient {
    var server: ServerConfig
    var accessToken: String?

    init(accessToken: String?, server: ServerConfig = ServerConfig.production) {
        self.accessToken = accessToken
        self.server = server
    }

    // MARK: - Accounts and sessions

    func createUser(_ user: NewUser) async throws -> CreateUserResponse {
        let data = try await send("POST", "users", json: user)
        return try decode(CreateUserResponse.self, data)
    }

    func authenticationChallenge(username: String) async throws -> AuthenticationChallenge {
        let data = try await send("POST", "sessions/" + pathSegment(username) + "/challenge")
        return try decode(AuthenticationChallenge.self, data)
    }

    func completeAuthenticationChallenge(username: String, _ finished: FinishedAuthenticationChallenge) async throws -> LoginResponse {
        let data = try await send("POST", "sessions/" + pathSegment(username) + "/challenge-response", json: finished)
        return try decode(LoginResponse.self, data)
    }

    func serverPublicKey() async throws -> Data {
        let data = try await send("GET", "public-key")
        return try decode(ServerPublicKeyResponse.self, data).publicKey
    }

    /// CreateSocketTicket returns a single-use ticket for opening the
    /// websocket with ?ticket= instead of the access token header.
    func createSocketTicket() async throws -> String {
        struct TicketResponse: Decodable {
            var ticket: String

            enum CodingKeys: String, CodingKey {
                case ticket = "ticket"
            }
        }
        let data = try await send("POST", "sessions/expiring-tickets")
        return try decode(TicketResponse.self, data).ticket
    }

    func deleteAccount() async throws {
        _ = try await send("DELETE", "users/me")
    }

    // MARK: - Users

    /// SearchUser looks up a user by username. It fails with
    /// OscarErrorCode.userNotFound when there is no such user.
    func searchUser(username: String) async throws -> SearchUserResult {
        var components = URLComponents()
        components.path = "users"
        components.queryItems = [URLQueryItem(name: "username", value: username)]
        guard let pathAndQuery = components.string else {
            throw OscarError.invalidResponse("unable to build search URL")
        }
        let data = try await send("GET", pathAndQuery)
        return try decode(SearchUserResult.self, data)
    }

    func userInfo(userID: Data) async throws -> UserInfo {
        let data = try await send("GET", "users/" + Hex.encode(userID))
        return try decode(UserInfo.self, data)
    }

    // MARK: - Backups

    /// Backup returns the stored backup. It fails with
    /// OscarErrorCode.backupNotFound when the account has none.
    func backup() async throws -> EncryptedData {
        let data = try await send("GET", "users/me/backup")
        return try decode(EncryptedData.self, data)
    }

    func saveBackup(_ backup: EncryptedData) async throws {
        _ = try await send("PUT", "users/me/backup", json: backup)
    }

    // MARK: - Messages

    func sendMessage(toUserID userID: Data, _ message: OutboundMessage) async throws {
        _ = try await send("POST", "users/" + Hex.encode(userID) + "/messages", json: message)
    }

    func messages() async throws -> [Message] {
        let data = try await send("GET", "messages")
        return try decode([Message].self, data)
    }

    func message(id: Int64) async throws -> Message {
        let data = try await send("GET", "messages/" + String(id))
        return try decode(Message.self, data)
    }

    func deleteMessage(id: Int64) async throws {
        _ = try await send("DELETE", "messages/" + String(id))
    }

    // MARK: - Drop boxes

    /// DropPackages stores one package in each drop box, replacing the
    /// package the box held. The request is multipart. Each part's name is
    /// the hex box id and its body is the package's JSON.
    func dropPackages(_ packages: [Data: EncryptedData]) async throws {
        let boundary = "zood-" + Hex.encode(Sodium.randomBytes(count: 16))
        var body = Data()
        for (boxID, package) in packages {
            let json = try WireJSON.encoder().encode(package)
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(Hex.encode(boxID))\"\r\n".utf8))
            body.append(Data("Content-Type: application/json\r\n\r\n".utf8))
            body.append(json)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        _ = try await send("POST", "drop-boxes/send", body: body, contentType: "multipart/form-data; boundary=\(boundary)")
    }

    // MARK: - Push tokens

    /// AddAPNSToken registers a device token (hex) for pushes to this
    /// account.
    func addAPNSToken(_ token: String) async throws {
        struct TokenBody: Encodable {
            var token: String

            enum CodingKeys: String, CodingKey {
                case token = "token"
            }
        }
        _ = try await send("POST", "users/me/apns-tokens", json: TokenBody(token: token))
    }

    func deleteAPNSToken(_ token: String) async throws {
        _ = try await send("DELETE", "users/me/apns-tokens/" + pathSegment(token))
    }

    /// AddLocationPushToken registers a location-push token (hex), which
    /// lets oscar wake the location push extension.
    func addLocationPushToken(_ token: String) async throws {
        struct TokenBody: Encodable {
            var token: String

            enum CodingKeys: String, CodingKey {
                case token = "token"
            }
        }
        _ = try await send("POST", "users/me/apns-location-tokens", json: TokenBody(token: token))
    }

    func deleteLocationPushToken(_ token: String) async throws {
        _ = try await send("DELETE", "users/me/apns-location-tokens/" + pathSegment(token))
    }

    // MARK: - Requests

    private func send<Body: Encodable>(_ method: String, _ path: String, json: Body) async throws -> Data {
        let body = try WireJSON.encoder().encode(json)
        return try await send(method, path, body: body, contentType: "application/json")
    }

    private func send(_ method: String, _ path: String, body: Data? = nil, contentType: String? = nil) async throws -> Data {
        guard let url = URL(string: path, relativeTo: server.baseURL) else {
            throw OscarError.invalidResponse("invalid path: " + path)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        if let contentType = contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        if let accessToken = accessToken {
            request.setValue(accessToken, forHTTPHeaderField: "X-Oscar-Access-Token")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await server.session.data(for: request)
        } catch let error as URLError {
            throw OscarError.network(error)
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw OscarError.invalidResponse("not an HTTP response")
        }
        if httpResponse.statusCode < 200 || httpResponse.statusCode > 299 {
            // A body that isn't oscar's error JSON leaves error nil.
            let errorResponse = try? WireJSON.decoder().decode(OscarErrorResponse.self, from: data)
            throw OscarError.server(status: httpResponse.statusCode, error: errorResponse)
        }
        return data
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try WireJSON.decoder().decode(type, from: data)
        } catch {
            throw OscarError.invalidResponse("\(T.self): \(error)")
        }
    }

    /// PathSegment percent-encodes everything except unreserved ASCII
    /// characters, so a typed username can't change the URL's path.
    private func pathSegment(_ value: String) -> String {
        let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
}
