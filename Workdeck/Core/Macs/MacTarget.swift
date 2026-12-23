/// The Mac to add, as it was picked or typed (other Macs spec §5). Descriptions give the case only: names and addresses are
/// never logged.
nonisolated enum MacTarget: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    case found(name: String, address: SSHAddress)
    /// Its name in `~/.ssh/config`.
    case configHost(String)
    case address(user: String?, SSHAddress)

    var description: String {
        switch self {
        case .found: "found"
        case .configHost: "configHost"
        case .address: "address"
        }
    }

    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .enum) }
}
