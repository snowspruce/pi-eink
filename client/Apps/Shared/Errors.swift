import Foundation
import PiKit

@MainActor
enum APIErrorMessage {
    /// Turns transport / HTTP errors into a short, localized explanation.
    static func describe(_ error: Error, settings: AppSettings) -> String {
        if error is CancellationError {
            return settings.t("error.cancelled")
        }
        if let api = error as? APIError {
            switch api.kind {
            case .transport:
                return "\(settings.t("error.network")): \(api.message)"
            case .http:
                guard let status = api.statusCode else { return api.message }
                let code = (api.code ?? "").lowercased()
                let messageCode = api.message.lowercased()
                func isCode(_ value: String) -> Bool { code == value || messageCode == value }
                if isCode("invalid_line") { return settings.t("error.invalidLine") }
                if isCode("line_not_found") { return settings.t("error.lineNotFound") }
                if isCode("ledger_unreadable") { return settings.t("error.ledgerUnreadable") }
                if isCode("supervisor_disabled") { return settings.t("error.supervisorDisabled") }
                if isCode("supervisor_busy") { return settings.t("error.supervisorBusy") }
                if isCode("supervisor_unavailable") { return settings.t("error.supervisorUnavailable") }
                if isCode("ledger_error") { return settings.t("workLedger.save.failed") }
                if isCode("goal_not_found") { return settings.t("error.goalNotFound") }
                if isCode("goal_not_manual") { return settings.t("error.goalNotManual") }
                if isCode("state_unavailable") { return settings.t("error.goalStateUnavailable") }
                if isCode("invalid_request") { return settings.t("error.invalidRequest") }
                if status == 403, api.code == "readonly" || api.message.lowercased().contains("readonly") {
                    return settings.t("error.readonly")
                }
                if status == 401 || status == 403 {
                    return "\(settings.t("error.unauthorized")) (HTTP \(status))"
                }
                if status == 404 {
                    return api.message.isEmpty ? settings.t("error.notFound") : api.message
                }
                if status == 413 {
                    return api.message.isEmpty ? settings.t("error.tooLarge") : api.message
                }
                if status == 502 || status == 503 || status == 504 {
                    return api.message.isEmpty ? settings.t("error.badGateway") : api.message
                }
                return api.message.isEmpty ? "HTTP \(status)" : "HTTP \(status): \(api.message)"
            case .decoding, .invalidResponse:
                return settings.t("error.badResponse")
            case .encoding, .invalidURL:
                return settings.t("error.invalidRequest")
            }
        }
        return error.localizedDescription
    }

    /// True for cancellation that we can safely ignore in UI code.
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let api = error as? APIError {
            return api.kind == .transport && api.message.lowercased().contains("cancel")
        }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }
}
