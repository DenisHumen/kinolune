// SPDX-License-Identifier: MPL-2.0
// TV-008: the core's PlatformAnnouncer on iOS, iPadOS and tvOS.
import Foundation

/// Announces services of the core through the system's Bonjour.
///
/// Raw multicast needs an entitlement on these systems; `NetService` only
/// needs the type in `NSBonjourServices` (Info.plist). The core listens on
/// the port itself, so `NWListener`, which wants to own the socket, does not
/// fit. `NetService` lives on the main run loop.
public final class NetServiceAnnouncer: PlatformAnnouncer, @unchecked Sendable {
    /// Touched on the main thread only, by `"<type>|<instance>"`.
    private var services: [String: NetService] = [:]

    public init() {}

    public func announce(serviceType: String, instance: String, port: UInt16, txt: [String: String]) throws {
        let record = NetService.data(fromTXTRecord: txt.mapValues { Data($0.utf8) })
        DispatchQueue.main.async { [self] in
            let key = serviceType + "|" + instance
            if let known = services[key], known.port == Int(port) {
                known.setTXTRecord(record)
                return
            }
            services[key]?.stop()
            let service = NetService(domain: "local.", type: serviceType + ".", name: instance, port: Int32(port))
            service.includesPeerToPeer = false
            service.setTXTRecord(record)
            service.publish()
            services[key] = service
        }
    }

    public func withdraw(serviceType: String, instance: String) {
        DispatchQueue.main.async { [self] in
            services.removeValue(forKey: serviceType + "|" + instance)?.stop()
        }
    }
}
