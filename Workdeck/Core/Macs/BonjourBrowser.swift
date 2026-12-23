import dnssd
import Foundation

/// The Macs that announce Remote Login on this network. The first search has macOS ask the user whether Workdeck may use it.
final class BonjourBrowser: ServiceBrowsing {
    private var search: ServiceSearch?

    func start(_ onChange: @escaping @MainActor ([FoundService], _ refused: Bool) -> Void) {
        stop()
        let search = ServiceSearch(onChange)
        self.search = search
        search.start()
    }

    func stop() {
        search?.stop()
        search = nil
    }

    deinit { search?.stop() }
}

/// One search. Its callbacks read it, or a service of it, by a plain pointer: a `DNSServiceRef` is deallocated on the queue its
/// callbacks come on, before what it points to goes, and nothing calls back after that.
private nonisolated final class ServiceSearch: @unchecked Sendable {
    /// All below is used on it alone.
    private let queue = DispatchQueue(label: "com.appcreators.workdeck.bonjour")
    private let onChange: @MainActor ([FoundService], Bool) -> Void
    private var browse: DNSServiceRef?
    private var places: [Place: Service] = [:]
    private var isRefused = false
    private var isStopped = false

    private nonisolated struct Place: Hashable {
        var name: String
        var interface: UInt32
    }

    /// A service on one interface.
    private nonisolated final class Service {
        unowned let search: ServiceSearch
        let name: String
        var resolve: DNSServiceRef?
        /// Once it is resolved.
        var found: FoundService?

        init(_ name: String, of search: ServiceSearch) {
            self.name = name
            self.search = search
        }

        func endResolve() {
            if let resolve { DNSServiceRefDeallocate(resolve) }
            resolve = nil
        }
    }

    init(_ onChange: @escaping @MainActor ([FoundService], Bool) -> Void) {
        self.onChange = onChange
    }

    func start() {
        queue.async { [self] in look() }
    }

    /// The search lives until this has run, and with it all that a callback before it reads.
    func stop() {
        queue.async { [self] in
            isStopped = true
            end()
        }
    }

    private func look() {
        guard !isStopped else { return }
        var error = DNSServiceBrowse(&browse, 0, 0, "_ssh._tcp", "local.", { _, flags, interface, error, name, type, domain, context in
            let search = Unmanaged<ServiceSearch>.fromOpaque(context!).takeUnretainedValue()
            guard error == kDNSServiceErr_NoError, let name, let type, let domain else { return search.failed(error) }
            if flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0 {
                search.came(name, type, domain, interface)
            } else {
                search.went(name, interface)
            }
        }, Unmanaged.passUnretained(self).toOpaque())
        if error == kDNSServiceErr_NoError { error = DNSServiceSetDispatchQueue(browse, queue) }
        guard error == kDNSServiceErr_NoError else { return failed(error) }
        // One that is allowed and finds nothing says nothing. One that failed by then has ended, and the next is not here yet.
        queue.asyncAfter(deadline: .now() + 1) { [self] in
            guard isRefused, browse != nil else { return }
            isRefused = false
            tell()
        }
    }

    /// Looks again soon: macOS may refuse while its question to the user is still open, and they may allow it later in System
    /// Settings.
    private func failed(_ error: DNSServiceErrorType) {
        end()
        isRefused = error == kDNSServiceErr_PolicyDenied
        tell()
        queue.asyncAfter(deadline: .now() + 2) { [self] in look() }
    }

    private func came(_ name: UnsafePointer<CChar>, _ type: UnsafePointer<CChar>, _ domain: UnsafePointer<CChar>, _ interface: UInt32) {
        let place = Place(name: String(cString: name), interface: interface)
        // Each open resolve holds a file descriptor, and anyone on the network can announce.
        guard places[place] == nil, places.count < 64 else { return }
        let service = Service(place.name, of: self)
        var error = DNSServiceResolve(&service.resolve, 0, interface, name, type, domain, { _, _, _, error, _, host, port, _, _, context in
            let service = Unmanaged<Service>.fromOpaque(context!).takeUnretainedValue()
            if error == kDNSServiceErr_NoError, let host {
                service.found = FoundService(name: service.name, host: String(cString: host), port: UInt16(bigEndian: port))
            }
            // Last: the texts it was given may go with it.
            service.endResolve()
            service.search.tell()
        }, Unmanaged.passUnretained(service).toOpaque())
        if error == kDNSServiceErr_NoError { error = DNSServiceSetDispatchQueue(service.resolve, queue) }
        guard error == kDNSServiceErr_NoError else { return service.endResolve() }
        places[place] = service
    }

    private func went(_ name: UnsafePointer<CChar>, _ interface: UInt32) {
        guard let service = places.removeValue(forKey: Place(name: String(cString: name), interface: interface)) else { return }
        service.endResolve()
        tell()
    }

    private func end() {
        places.values.forEach { $0.endResolve() }
        places = [:]
        if let browse { DNSServiceRefDeallocate(browse) }
        browse = nil
    }

    private func tell() {
        let (found, refused) = (places.values.compactMap(\.found), isRefused)
        DispatchQueue.main.async { [onChange] in onChange(found, refused) }
    }
}
