import Foundation
@testable import Michael

/// A StubResponse is what StubServer answers to a request.
struct StubResponse {
    var status: Int
    var body: Data

    static func ok(_ body: Data = Data()) -> StubResponse {
        return StubResponse(status: 200, body: body)
    }

    static func error(status: Int, code: Int) -> StubResponse {
        return StubResponse(status: status, body: Data(#"{"error_message":"stub error","error_code":\#(code)}"#.utf8))
    }

    /// NetworkFailure makes the request fail with URLError.notConnectedToInternet.
    static let networkFailure = StubResponse(status: -1, body: Data())
}

/// A RecordedRequest is a request StubServer received.
struct RecordedRequest {
    var method: String
    var path: String        // without the /1/ prefix, with the query
    var headers: [String: String]
    var body: Data
}

/// StubServer answers HTTP requests in tests without a network. Create a
/// ServerConfig with serverConfig() and set respond to choose the responses.
///
/// URLProtocol subclasses are created by URLSession, so the state is static.
/// Tests that use it run one at a time.
final class StubServer: URLProtocol {
    nonisolated(unsafe) static var respond: ((RecordedRequest) -> StubResponse)?
    nonisolated(unsafe) static var requests: [RecordedRequest] = []

    static func reset() {
        respond = nil
        requests = []
    }

    static func serverConfig() -> ServerConfig {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        return ServerConfig(baseURL: URL(string: "https://stub.zood.test/1/")!,
                            socketURL: URL(string: "wss://stub.zood.test/1/sockets")!,
                            session: URLSession(configuration: configuration))
    }

    override class func canInit(with request: URLRequest) -> Bool {
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        return request
    }

    override func startLoading() {
        guard let url = request.url else {
            return
        }
        var path = url.path
        if path.hasPrefix("/1/") {
            path = String(path.dropFirst(3))
        }
        if let query = url.query {
            path += "?" + query
        }
        let recorded = RecordedRequest(method: request.httpMethod ?? "GET", path: path,
                                       headers: request.allHTTPHeaderFields ?? [:], body: readBody())
        StubServer.requests.append(recorded)

        var response = StubResponse.ok()
        if let respond = StubServer.respond {
            response = respond(recorded)
        }
        if response.status < 0 {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let httpResponse = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: httpResponse, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
    }

    /// ReadBody returns the request body. URLSession moves httpBody into a
    /// stream before it reaches a URLProtocol.
    private func readBody() -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return Data()
        }
        var body = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        stream.open()
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 {
                break
            }
            body.append(contentsOf: buffer[0..<count])
        }
        stream.close()
        return body
    }
}
