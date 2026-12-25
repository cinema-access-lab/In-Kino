// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A response with a status other than 200.
public struct HTTPStatusError: LocalizedError, Equatable {
    public let code: Int

    public init(code: Int) {
        self.code = code
    }

    public var errorDescription: String? { "HTTP \(code)" }
}

/// Sorts network failures into the few cases a user can do something about.
public enum ConnectionProblem: Equatable {
    case noServer
    case timeout
    case unknownHost
    case notFound
    case httpError(Int)
    case httpsRequired
    case secureConnection
    case other

    public init(_ error: Error) {
        if let status = error as? HTTPStatusError {
            self = status.code == 404 ? .notFound : .httpError(status.code)
            return
        }
        guard let code = (error as? URLError)?.code else {
            self = .other
            return
        }
        switch code {
        case .timedOut:
            self = .timeout
        case .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet, .dataNotAllowed:
            // The message for this case also mentions the internet connection.
            self = .unknownHost
        case .appTransportSecurityRequiresSecureConnection:
            self = .httpsRequired
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
            .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot,
            .clientCertificateRejected, .clientCertificateRequired:
            self = .secureConnection
        case .cannotConnectToHost, .networkConnectionLost, .badServerResponse:
            self = .noServer
        default:
            self = .other
        }
    }
}
