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
/// `NWBrowser` gives the instance name and TXT record, `NetService` the port
/// and the addresses. A connection to the service endpoint, the way Apple
/// suggests now, is not used: it never ends where a VPN has the default
/// route or the loopback interface comes first, and the other side takes it
/// for a visitor (TV-008).
///
/// ```swift
/// let discovery = LanDiscovery(browser: NWBrowserPlatformBrowser(), ownIds: [])
/// try discovery.listen(listener: myListener)
/// try discovery.browse(kinds: discoverySourceKinds())
/// ```
public final class NWBrowserPlatformBrowser: PlatformBrowser, @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.kinolune.discovery")
    private let lock = NSLock()
    private var browsers: [String: NWBrowser] = [:]
    /// Services that are there, by `"<type>|<instance>"`.
    private var present: [String: Resolver] = [:]

    public init() {}

    deinit {
        for browser in browsers.values { browser.cancel() }
        for resolver in present.values { resolver.stop() }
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
        let (browser, resolvers) = locked { () -> (NWBrowser?, [Resolver]) in
            let prefix = serviceType + "|"
            let keys = present.keys.filter { $0.hasPrefix(prefix) }
            return (browsers.removeValue(forKey: serviceType), keys.compactMap { present.removeValue(forKey: $0) })
        }
        browser?.cancel()
        resolvers.forEach { $0.stop() }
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
                locked { present.removeValue(forKey: "\(serviceType)|\(name)") }?.stop()
                sink.serviceLost(instance: name)
            default:
                break
            }
        }
    }

    /// Bonjour names a service once per network interface: only the first
    /// time, or with another TXT record, is there something to ask.
    private func found(_ result: NWBrowser.Result, serviceType: String, sink: PlatformSink) {
        guard case let .service(name, type, domain, _) = result.endpoint else { return }
        let key = "\(serviceType)|\(name)"
        let txt = Self.txtEntries(result.metadata)
        let (old, made) = locked { () -> (Resolver?, Resolver?) in
            let old = present[key]
            guard old?.txt != txt else { return (nil, nil) }
            let made = Resolver(name: name, type: type, domain: domain, txt: txt, known: old, sink: sink)
            present[key] = made
            return (old, made)
        }
        old?.stop()
        made?.start()
    }

    /// TXT entries of a Bonjour result.
    static func txtEntries(_ metadata: NWBrowser.Result.Metadata) -> [TxtEntry] {
        guard case let .bonjour(record) = metadata else { return [] }
        return record.dictionary
            .map { TxtEntry(key: $0.key, value: Data($0.value.utf8)) }
            .sorted { $0.key < $1.key }
    }
}

/// Asks the system for the port and the addresses of one service until it
/// is stopped, and reports them.
final class Resolver: NSObject, NetServiceDelegate, @unchecked Sendable {
    let txt: [TxtEntry]
    private let name: String
    private let sink: PlatformSink
    private let type: String
    private let domain: String
    /// This and what follows: on the main thread. A `NetService` belongs to
    /// the run loop of the thread that makes it.
    private var service: NetService?
    private var port: UInt16
    private var addresses: [String]
    private var stopped = false

    /// `known`: the same service before its TXT record changed. Its address
    /// serves until the new one is there.
    init(name: String, type: String, domain: String, txt: [TxtEntry], known: Resolver?, sink: PlatformSink) {
        self.name = name
        self.txt = txt
        self.sink = sink
        port = known?.port ?? 0
        addresses = known?.addresses ?? []
        self.type = type.hasSuffix(".") ? type : type + "."
        self.domain = domain
    }

    func start() {
        report()
        DispatchQueue.main.async { [self] in
            guard !stopped else { return }
            let service = NetService(domain: domain, type: type, name: name)
            service.delegate = self
            self.service = service
            // 0: until stopped, as more addresses come.
            service.resolve(withTimeout: 0)
        }
    }

    func stop() {
        DispatchQueue.main.async { [self] in
            stopped = true
            service?.delegate = nil
            service?.stop()
            service = nil
        }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        let found = (sender.addresses ?? []).compactMap(Self.address)
        guard !stopped, !found.isEmpty, let port = UInt16(exactly: sender.port) else { return }
        self.port = port
        addresses = found
        report()
    }

    func netService(_ sender: NetService, didNotResolve _: [String: NSNumber]) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !self.stopped else { return }
            self.service?.resolve(withTimeout: 0)
        }
    }

    private func report() {
        sink.serviceFound(service: PlatformService(instance: name, host: "", port: port, addresses: addresses, txt: txt))
    }

    /// The address of a `sockaddr`. Link-local IPv6 is left out: without its
    /// zone nobody can connect to it. Loopback stays: a service of this very
    /// device may have no other, and the core takes it last.
    static func address(_ data: Data) -> String? {
        data.withUnsafeBytes { raw -> String? in
            guard let base = raw.baseAddress, raw.count >= MemoryLayout<sockaddr>.size else { return nil }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(raw.count)
            guard getnameinfo(
                base.assumingMemoryBound(to: sockaddr.self), length, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST
            ) == 0 else { return nil }
            let found = String(cString: text)
            return found.lowercased().hasPrefix("fe80:") ? nil : found
        }
    }
}
