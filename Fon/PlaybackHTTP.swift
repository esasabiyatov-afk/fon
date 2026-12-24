import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Результат уже выполняемого запроса. В журнал попадают только числовые поля
/// и фиксированные метки. URL и текст ошибки могут содержать данные сессии.
struct PlaybackHTTP {
    let data: Data
    let response: HTTPURLResponse?
    let failure: String?
    let milliseconds: Int

    var status: Int { response?.statusCode ?? 0 }
    var opens: Bool { failure == nil && (status == 200 || status == 206) && !data.isEmpty }

    var summary: String {
        let result = failure ?? (response == nil ? "нет HTTP-ответа" : "HTTP \(status)")
        var text = "\(result), \(data.count) байт"
        if status == 206, let range = response?.value(forHTTPHeaderField: "Content-Range"),
           let size = range.split(separator: "/").last.flatMap({ Int64($0) }), size > 0 {
            text += ", всего \(size)"
        }
        return text + ", \(milliseconds) мс"
    }

    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if error is CancellationError { return "отменено" }
        guard ns.domain == NSURLErrorDomain else { return "ошибка транспорта (\(ns.code))" }
        let label: String
        switch ns.code {
        case NSURLErrorCancelled: label = "отменено"
        case NSURLErrorTimedOut: label = "тайм-аут"
        case NSURLErrorNotConnectedToInternet: label = "нет сети"
        case NSURLErrorNetworkConnectionLost: label = "соединение оборвалось"
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: label = "ошибка DNS"
        case NSURLErrorCannotConnectToHost: label = "нет соединения с сервером"
        case NSURLErrorSecureConnectionFailed: label = "ошибка TLS"
        default: label = "ошибка сети"
        }
        return "\(label) (\(ns.code))"
    }

    static func send(_ request: URLRequest, session: URLSession = .shared) async -> PlaybackHTTP {
        let start = ProcessInfo.processInfo.systemUptime
        func elapsed() -> Int { Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
        do {
            let (data, reply) = try await session.data(for: request)
            return PlaybackHTTP(data: data, response: reply as? HTTPURLResponse, failure: nil, milliseconds: elapsed())
        } catch {
            return PlaybackHTTP(data: Data(), response: nil, failure: describe(error), milliseconds: elapsed())
        }
    }
}
