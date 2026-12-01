import Foundation

/// The check of an address, a name and a password before anything is stored. It answers within seconds, and when
/// it fails it says which of the three is wrong and what to do.
enum CloudCheck {
    /// Seconds the server has to answer.
    static let timeout: Double = 15

    static func explain(_ error: URLError, url: URL?) -> Error {
        if error.code == .cancelled { return CancellationError() }
        let host = url?.host ?? error.failingURL?.host ?? "the server"
        if let reason = error.networkUnavailableReason, reason == .expensive || reason == .constrained {
            return CloudError.unreachable(reason == .constrained
                ? "This network is in Low Data Mode, and the app uploads nothing there. Use another network, or switch Low Data Mode off."
                : "\"Upload on Wi-Fi only\" is on, and this phone is on mobile data.")
        }
        let port = url?.port.map { " on port \($0)" } ?? ""
        switch error.code {
        case .notConnectedToInternet where !WebDAVDrive.isLocal(host), .dataNotAllowed, .internationalRoamingOff:
            return CloudError.unreachable("This phone has no internet connection.")
        case .cannotFindHost, .dnsLookupFailed:
            return CloudError.unreachable("No server is known as \(host). Check the address for a typing mistake. \(reachHint(host))")
        case .cannotConnectToHost, .networkConnectionLost, .badServerResponse, .cannotParseResponse:
            return CloudError.unreachable("\(host) refused the connection\(port). Check the port, and whether the address starts with https:// or http://. \(reachHint(host))")
        case .timedOut, .notConnectedToInternet:
            return CloudError.unreachable("\(host) did not answer\(port) within \(Int(timeout)) seconds. \(reachHint(host))")
        case .secureConnectionFailed:
            return CloudError.unreachable("\(host) did not answer with https\(port). Check the port. Inside your own network, http:// works too.")
        default:
            let known = CloudHTTP.explain(error)
            return (known as? CloudError) == .offline ? CloudError.unreachable("\(host): \(error.localizedDescription) \(reachHint(host))") : known
        }
    }

    /// Why a phone often cannot reach this kind of address, and what to do about it.
    static func reachHint(_ host: String) -> String {
        let host = host.lowercased()
        if host.hasSuffix(".ts.net") || isTailscale(host) { return "This is a Tailscale address: switch Tailscale on on this phone." }
        if WebDAVDrive.isLocal(host) {
            return "This address works only in the server's own network. Join its Wi-Fi, and allow Local Network for Health Access in the Settings app, under Apps."
        }
        return "If the server is behind a VPN, switch the VPN on."
    }

    /// 100.64.0.0/10, the addresses Tailscale gives out.
    private static func isTailscale(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    /// The folder the user named: is it there, does it speak WebDAV, may this name write into it?
    static func webdav(_ status: Int, body: Data, url: URL) -> CloudError? {
        let host = url.host ?? "The server"
        let text = CloudHTTP.snippet(body)
        switch status {
        case 207:
            if let xml = try? CloudXML.parse(body, records: ["response"]), !xml.records.isEmpty { return nil }
            return notWebDAV(host)
        case 401: return .unexpected("\(host) did not accept that user name and password. Some servers want an app password, made in their settings.")
        case 403: return .unexpected("\(host) does not allow this user name to open that folder. Check the part of the address after the host name.")
        case 404, 410: return .unexpected("\(host) answers, but the folder \(url.path.isEmpty ? "/" : url.path) is not there. Check the part of the address after the host name.")
        case 400 where text.localizedCaseInsensitiveContains("https"):
            return .unexpected("\(host) wants https:// on this port, not http://.")
        case 429: return .unexpected("\(host) asks to wait. Try again in a few minutes.")
        case 500...599 where status != 501: return .unexpected("\(host) has a problem of its own (error \(status)). Try again later, or look at the server.")
        default: return notWebDAV(host)
        }
    }

    private static func notWebDAV(_ host: String) -> CloudError {
        .unexpected("\(host) answers, but not as a WebDAV server. Check the part of the address after the host name. Nextcloud: /remote.php/dav/files/your-name")
    }

    /// The answer to making the Health Access folder there.
    static func makeFolder(_ status: Int, host: String) -> CloudError? {
        switch status {
        case 200..<300, 301, 302, 405: return nil
        case 401, 403: return .unexpected("\(host) lets this user name read that folder, but not write into it.")
        case 507: return .unexpected("There is no space left on \(host).")
        default: return .unexpected("\(host) did not let the app make its folder there (error \(status)).")
        }
    }

    static func s3(_ error: CloudError) -> CloudError {
        guard case .http(let status, let text) = error else {
            return error == .signInExpired ? .unexpected("The storage did not accept that access key and secret key.") : error
        }
        if text.contains("AuthorizationHeaderMalformed") || text.contains("PermanentRedirect") || status == 301 {
            return .unexpected("The bucket is in another region. Fill in Region.")
        }
        if text.contains("InvalidAccessKeyId") { return .unexpected("The storage does not know that access key.") }
        if text.contains("SignatureDoesNotMatch") { return .unexpected("The secret key does not belong to that access key.") }
        switch status {
        case 403: return .unexpected("The storage did not accept that key for this bucket. The key needs to read, write and list.")
        case 404: return .unexpected("There is no such bucket at that address.")
        case 500...599: return .unexpected("The storage has a problem of its own (error \(status)). Try again later.")
        default: return .unexpected("The storage answered \(status)\(text.isEmpty ? "." : ": \(text)")")
        }
    }
}
