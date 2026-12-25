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
        let denied = result(403, 0)
        let disconnect = PlaybackHTTP(data: Data(), response: nil, failure: "обрыв", milliseconds: 5)
        precondition(disconnect.mediaRefusal(after: denied) == .direct)
        precondition(result(500, 0).mediaRefusal(after: denied) == .direct)
        precondition(denied.mediaRefusal(after: disconnect) == .direct)
        precondition(result(206, 1024).mediaRefusal(after: denied) == nil)
        precondition(disconnect.mediaRefusal(after: result(500, 0)) == nil)
        let forbidden = HTTPURLResponse(url: URL(string: "https://secret.googlevideo.com/secret?token=secret")!,
            statusCode: 403, httpVersion: nil, headerFields: [
                "Age": "42", "Retry-After": "secret", "WWW-Authenticate": "Bearer secret", "Set-Cookie": "secret"
            ])!
        let network = RefusalTrace.describe(.sabr, response: forbidden, source: .networkLoad,
                                            proxy: false, reused: true, redirects: 1)
        precondition(network.contains("источник: сеть") && network.contains("домен: googlevideo.com"))
        precondition(network.contains("Age: 42 с") && network.contains("повторное"))
        precondition(network.contains("есть Retry-After") && network.contains("есть WWW-Authenticate"))
        precondition(!network.contains("secret"))
        let local = RefusalTrace.describe(.direct, response: forbidden, source: .localCache,
                                          proxy: nil, reused: nil, redirects: 0)
        precondition(local.contains("локальный кэш") && !local.contains("прокси"))
        let unknown = RefusalTrace.describe(.direct, response: result(403, 0).response!, source: nil,
                                            proxy: nil, reused: nil, redirects: 0)
        precondition(unknown.contains("источник: неизвестно") && unknown.contains("домен: другой"))
        precondition(!unknown.contains("secret"))
        let t = Date(timeIntervalSince1970: 1_000)
        var refused = RefusedTracks()
        refused.record("a", now: t)
        precondition(!refused.contains("b", now: t))
        refused.record("b", now: t.addingTimeInterval(15))
        precondition(refused.contains("a", now: t.addingTimeInterval(59.9)))
        precondition(!refused.contains("a", now: t.addingTimeInterval(60)))
        precondition(refused.contains("b", now: t.addingTimeInterval(60)))
        precondition(!refused.contains("b", now: t.addingTimeInterval(75)))
        var recent = RefusedTracks()
        precondition(!recent.preferWeb(automaticPaused: true, now: t))
        recent.record("a", now: t)
        recent.record("a", now: t)
        precondition(!recent.preferWeb(automaticPaused: false, now: t))
        precondition(recent.preferWeb(automaticPaused: true, now: t))
        recent.record("b", now: t.addingTimeInterval(1))
        precondition(recent.preferWeb(automaticPaused: false, now: t.addingTimeInterval(2)))
        precondition(!recent.preferWeb(automaticPaused: false, now: t.addingTimeInterval(60)))
        precondition(recent.preferWeb(automaticPaused: true, now: t.addingTimeInterval(61)))
        precondition(!recent.preferWeb(automaticPaused: true, now: t.addingTimeInterval(301)))
        // Сценарий 1.120: автозагрузки встали, через 4 с плеер получил 403.
        var downloads = AutoDownloadBackoff()
        var playback = RefusedTracks()
        for offset in [-4.0, -2, 0] { _ = downloads.record(denied: true, now: t.addingTimeInterval(offset)) }
        func useWeb(_ offset: Double) -> Bool {
            let now = t.addingTimeInterval(offset)
            return playback.preferWeb(automaticPaused: downloads.isPaused(now: now), now: now)
        }
        precondition(!useWeb(0))
        playback.record("track", now: t.addingTimeInterval(4))
        precondition(useWeb(4) && useWeb(64) && useWeb(299.9))
        precondition(!useWeb(300))
        playback = RefusedTracks()
        precondition(!useWeb(65))

        func recovery(_ foreground: Bool, _ denied: Bool, _ automatic: Bool,
                      _ failures: Int, saved: Int? = nil) -> PlaybackRecovery {
            PlaybackRecovery.decide(onScreen: foreground, denied: denied, playedOnce: true,
                                    automatic: automatic, failures: failures) {
                precondition(!foreground && automatic && (denied || failures >= 3))
                return saved
            }
        }
        precondition(recovery(true, true, false, 1) == .web)
        precondition(recovery(true, true, true, 1) == .web)
        precondition(recovery(true, false, true, 1) == .advance)
        precondition(recovery(true, false, true, 2) == .web)
        precondition(recovery(false, true, false, 1, saved: 8) == .pause)
        precondition(recovery(false, true, true, 1, saved: 8) == .saved(8))
        precondition(recovery(false, true, true, 1) == .advance)
        precondition(recovery(false, true, true, 3) == .pause)
        precondition(recovery(false, false, true, 3, saved: 8) == .saved(8))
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
