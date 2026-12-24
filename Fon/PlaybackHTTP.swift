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

    var mediaRefusal: MediaRefusal? { status == 403 ? .direct : nil }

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

/// Отказ именно в выдаче медиа. HTTP-ошибка страницы и ошибка сети — другие случаи.
enum MediaRefusal: String, LocalizedError {
    case direct = "прямая ссылка"
    case sabr = "SABR"

    var errorDescription: String? { rawValue + ": HTTP 403" }
}

/// Не переносим отказ одного трека на остальные. Храним только в памяти.
struct RefusedTracks {
    private var until: [String: Date] = [:]

    mutating func record(_ id: String, now: Date = Date()) {
        until = until.filter { $0.value > now }
        until[id] = now.addingTimeInterval(60)
    }

    /// Один отказ может относиться только к треку. Для остальных ждём подтверждения
    /// от второго трека или уже приостановленной очереди. Новых проверок не запускаем.
    func preferWeb(automaticPaused: Bool, now: Date = Date()) -> Bool {
        until.values.lazy.filter { $0 > now }.prefix(2).count >= (automaticPaused ? 1 : 2)
    }

    func contains(_ id: String, now: Date = Date()) -> Bool {
        guard let deadline = until[id] else { return false }
        return deadline > now
    }
}

/// Учитываем только задания автоматической очереди. Ручные действия не меняют её состояние.
struct AutoDownloadBackoff {
    private var refusals: [Date] = []
    private var until = Date.distantPast

    func isPaused(now: Date = Date()) -> Bool { now < until }

    /// Возвращает true один раз при начале паузы.
    mutating func record(denied: Bool, now: Date = Date()) -> Bool {
        guard !isPaused(now: now) else { return false }
        guard denied else {
            refusals.removeAll()
            return false
        }
        refusals.removeAll { now.timeIntervalSince($0) > 60 }
        refusals.append(now)
        guard refusals.count >= 3 else { return false }
        refusals.removeAll()
        until = now.addingTimeInterval(300)
        return true
    }
}

/// В фоне оставляем выбранный вручную трек на месте. При автоматическом переходе
/// можно продолжить с ближайшей локальной записи этого же списка.
enum PlaybackRecovery: Equatable {
    case web, advance, pause, saved(Int)

    static func decide(onScreen: Bool, denied: Bool, playedOnce: Bool, automatic: Bool,
                       failures: Int, nextSaved: () -> Int?) -> Self {
        if onScreen { return denied || !playedOnce || failures >= 2 ? .web : .advance }
        if denied && !automatic { return .pause }
        if automatic && (denied || failures >= 3), let index = nextSaved() { return .saved(index) }
        return failures < 3 ? .advance : .pause
    }
}
