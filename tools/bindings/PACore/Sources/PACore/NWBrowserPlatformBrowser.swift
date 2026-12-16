// SPDX-License-Identifier: MPL-2.0
// NET-020: the core's PlatformBrowser on iOS, iPadOS and tvOS (ADR-0019).
import Foundation
import Network

/// Bonjour browsing for the core through `NWBrowser`.
///
/// Raw multicast on iOS and tvOS needs an entitlement Apple grants by hand;
/// `NWBrowser` only needs `NSLocalNetworkUsageDescription` and the types of
/// `bonjourServices()` in `NSBonjourServices` (Info.plist). The first browse
/// shows the Local Network permission prompt.
///
/// `NWBrowser` gives the instance name and TXT record. The address comes
/// from a short TCP connection to the service endpoint (Apple's way to
/// resolve without `NetService`): the service is reported again with the
/// address and port once it answers, within ``resolveTimeout``, and tried
/// again while the service is there. Bonjour reports a service once per
/// network interface, milliseconds apart: that neither restarts a resolve
/// nor forgets a known address (TV-008).
///
/// ```swift
/// let discovery = LanDiscovery(browser: NWBrowserPlatformBrowser(), ownIds: [])
/// try discovery.listen(listener: myListener)
/// try discovery.browse(kinds: discoverySourceKinds())
/// ```
public final class NWBrowserPlatformBrowser: PlatformBrowser, @unchecked Sendable {
    /// How long a resolving connection may take.
    public let resolveTimeout: TimeInterval

    private let queue = DispatchQueue(label: "app.kinolune.discovery")
    private let lock = NSLock()
    private var browsers: [String: NWBrowser] = [:]
    /// Resolving connections by `"<type>|<instance>"`.
    private var resolving: [String: NWConnection] = [:]
    /// Services that are there, by the same key.
    private var present: [String: Present] = [:]

    private struct Present {
        var endpoint: NWEndpoint
        var txt: [TxtEntry]
        var address: (host: NWEndpoint.Host, port: UInt16)?
        var tries = 0
    }

    /// Pause before the next try to resolve: 1 s at first, 10 s at most.
    private static func pause(after tries: Int) -> TimeInterval { min(Double(max(tries, 1)), 10) }

    public init(resolveTimeout: TimeInterval = 3) {
        self.resolveTimeout = resolveTimeout
    }

    deinit {
        for browser in browsers.values { browser.cancel() }
        for connection in resolving.values { connection.cancel() }
    }

    public func startBrowse(serviceType: String, sink: PlatformSink) throws {
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(type: serviceType, domain: nil),
            using: parameters
        )
        browser.browseResultsChangedHandler = { [weak self] _, changes in
            self?.handle(changes, serviceType: serviceType, sink: sink)
        }
        browser.stateUpdateHandler = { state in
            switch state {
            case let .failed(error), let .waiting(error):
                // Local Network permission denied, or no network: the list
                // stays empty; nothing to report to the core.
                NSLog("Kinolune discovery %@: %@", serviceType, "\(error)")
            default:
                break
            }
        }
        let previous = locked { () -> NWBrowser? in
            let old = browsers[serviceType]
            browsers[serviceType] = browser
            return old
        }
        previous?.cancel()
        browser.start(queue: queue)
    }

    public func stopBrowse(serviceType: String) {
        let (browser, connections) = locked { () -> (NWBrowser?, [NWConnection]) in
            let prefix = serviceType + "|"
            let keys = resolving.keys.filter { $0.hasPrefix(prefix) }
            present = present.filter { !$0.key.hasPrefix(prefix) }
            return (browsers.removeValue(forKey: serviceType), keys.compactMap { resolving.removeValue(forKey: $0) })
        }
        browser?.cancel()
        connections.forEach { $0.cancel() }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func handle(_ changes: Set<NWBrowser.Result.Change>, serviceType: String, sink: PlatformSink) {
        for change in changes {
            switch change {
            case let .added(result):
                found(result, serviceType: serviceType, sink: sink)
            case let .changed(old: _, new: result, flags: _):
                found(result, serviceType: serviceType, sink: sink)
            case let .removed(result):
                guard case let .service(name, _, _, _) = result.endpoint else { continue }
                let key = "\(serviceType)|\(name)"
                _ = locked { present.removeValue(forKey: key) }
                cancelResolve(key: key)
                sink.serviceLost(instance: name)
            default:
                break
            }
        }
    }

    private func found(_ result: NWBrowser.Result, serviceType: String, sink: PlatformSink) {
        guard case let .service(name, _, _, _) = result.endpoint else { return }
        let key = "\(serviceType)|\(name)"
        let (known, busy) = locked { () -> (Present, Bool) in
            var service = present[key] ?? Present(endpoint: result.endpoint, txt: [])
            let moved = service.txt != Self.txtEntries(result.metadata)
            service.endpoint = result.endpoint
            service.txt = Self.txtEntries(result.metadata)
            service.tries = 0
            present[key] = service
            // A new TXT record may come with a new port: the address is
            // asked again, and the known one serves until then.
            return (service, resolving[key] != nil || (service.address != nil && !moved))
        }
        report(known, name: name, sink: sink)
        if !busy { resolve(key: key, name: name, sink: sink) }
    }

    private func report(_ service: Present, name: String, sink: PlatformSink) {
        let address = service.address.flatMap { Self.address($0.host) }
        sink.serviceFound(service: PlatformService(
            instance: name,
            host: address == nil ? service.address.map { Self.string($0.host) } ?? "" : "",
            port: service.address?.port ?? 0,
            addresses: address.map { [$0] } ?? [],
            txt: service.txt
        ))
    }

    /// Connects to the service for its address, again and again while it is
    /// there.
    private func resolve(key: String, name: String, sink: PlatformSink) {
        let connection = locked { () -> NWConnection? in
            guard resolving[key] == nil, var service = present[key] else { return nil }
            service.tries += 1
            present[key] = service
            let made = NWConnection(to: service.endpoint, using: .tcp)
            resolving[key] = made
            return made
        }
        guard let connection else { return }
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                guard case let .hostPort(host, port)? = connection.currentPath?.remoteEndpoint else {
                    self.again(key: key, name: name, sink: sink, after: connection)
                    return
                }
                let service = self.locked { () -> Present? in
                    self.present[key]?.address = (host, port.rawValue)
                    return self.present[key]
                }
                self.cancelResolve(key: key, only: connection)
                if let service { self.report(service, name: name, sink: sink) }
            case .failed, .waiting:
                self.again(key: key, name: name, sink: sink, after: connection)
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + resolveTimeout) { [weak self, weak connection] in
            guard let connection else { return }
            self?.again(key: key, name: name, sink: sink, after: connection)
        }
    }

    /// `connection` gave no address: the next try, unless it was given up.
    private func again(key: String, name: String, sink: PlatformSink, after connection: NWConnection) {
        let tries = locked { resolving[key] === connection ? present[key]?.tries : nil }
        cancelResolve(key: key, only: connection)
        guard let tries else { return }
        queue.asyncAfter(deadline: .now() + Self.pause(after: tries)) { [weak self] in
            self?.resolve(key: key, name: name, sink: sink)
        }
    }

    /// Forgets the resolving connection of `key` (only if it is `only`,
    /// when given) and cancels it.
    private func cancelResolve(key: String, only: NWConnection? = nil) {
        let current = locked { () -> NWConnection? in
            guard let current = resolving[key], only == nil || current === only else { return nil }
            resolving[key] = nil
            return current
        }
        current?.cancel()
        only?.cancel()
    }

    /// TXT entries of a Bonjour result.
    static func txtEntries(_ metadata: NWBrowser.Result.Metadata) -> [TxtEntry] {
        guard case let .bonjour(record) = metadata else { return [] }
        return record.dictionary
            .map { TxtEntry(key: $0.key, value: Data($0.value.utf8)) }
            .sorted { $0.key < $1.key }
    }

    /// An IP address without the IPv6 zone, `nil` for a host name.
    static func address(_ host: NWEndpoint.Host) -> String? {
        switch host {
        case let .ipv4(a):
            return "\(a)"
        case let .ipv6(a):
            return "\(a)".split(separator: "%").first.map(String.init)
        default:
            return nil
        }
    }

    /// A host as text (`nas.local`, `192.168.1.2`).
    static func string(_ host: NWEndpoint.Host) -> String {
        if case let .name(name, _) = host { return name }
        return address(host) ?? "\(host)"
    }
}
