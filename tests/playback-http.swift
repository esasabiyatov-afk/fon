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
        precondition(result(403, 0).mediaRefusal == .direct)
        precondition(result(403, 100).mediaRefusal == .direct)
        for status in [200, 206, 401, 404, 429, 500] {
            precondition(result(status, 0).mediaRefusal == nil)
        }
        let t = Date(timeIntervalSince1970: 1_000)
        var refused = RefusedTracks()
        refused.record("a", now: t)
        precondition(!refused.contains("b", now: t))
        refused.record("b", now: t.addingTimeInterval(15))
        precondition(refused.contains("a", now: t.addingTimeInterval(59.9)))
        precondition(!refused.contains("a", now: t.addingTimeInterval(60)))
        precondition(refused.contains("b", now: t.addingTimeInterval(60)))
        precondition(!refused.contains("b", now: t.addingTimeInterval(75)))
        var automatic = AutoDownloadBackoff()
        func sample(_ seconds: Double, _ denied: Bool = true) -> Bool {
            automatic.record(denied: denied, now: t.addingTimeInterval(seconds))
        }
        precondition(!sample(0) && !sample(1))
        precondition(!sample(2, false)) // успех или другая ошибка прерывает серию
        precondition(!sample(3) && !sample(4))
        precondition(!sample(66)) // отказы старше минуты уже не учитываются
        precondition(!sample(70) && sample(74))
        precondition(automatic.isPaused(now: t.addingTimeInterval(74)))
        precondition(!sample(100)) // не продлеваем уже начавшуюся паузу
        precondition(automatic.isPaused(now: t.addingTimeInterval(373.9)))
        precondition(!automatic.isPaused(now: t.addingTimeInterval(374)))
        precondition(!sample(374) && !sample(375) && sample(376))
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
