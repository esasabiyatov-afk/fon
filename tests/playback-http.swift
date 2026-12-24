// swiftc Fon/PlaybackHTTP.swift tests/playback-http.swift -o /tmp/fon-http && /tmp/fon-http
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct PlaybackHTTPTests {
    static func main() {
        let url = URL(string: "https://example.invalid/path?private=secret")!
        func result(_ code: Int, _ size: Int) -> PlaybackHTTP {
            let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil,
                headerFields: ["Content-Range": "bytes 0-1023/12345", "Set-Cookie": "secret"])!
            return PlaybackHTTP(data: Data(count: size), response: response, failure: nil, milliseconds: 35)
        }
        precondition(result(206, 1024).opens)
        precondition(result(206, 1024).summary == "HTTP 206, 1024 байт, всего 12345, 35 мс")
        precondition(result(200, 128).opens)
        precondition(!result(200, 0).opens)
        precondition(!result(206, 0).opens)
        precondition(!result(403, 100).opens)
        precondition(result(403, 100).summary == "HTTP 403, 100 байт, 35 мс")
        for (code, label) in [(NSURLErrorTimedOut, "тайм-аут"), (NSURLErrorCancelled, "отменено"),
                              (NSURLErrorNetworkConnectionLost, "соединение оборвалось"),
                              (NSURLErrorDNSLookupFailed, "ошибка DNS")] {
            let error = NSError(domain: NSURLErrorDomain, code: code,
                                userInfo: [NSLocalizedDescriptionKey: url.absoluteString])
            precondition(PlaybackHTTP.describe(error) == "\(label) (\(code))")
        }
        precondition(PlaybackHTTP.describe(CancellationError()) == "отменено")
        print("OK")
    }
}
