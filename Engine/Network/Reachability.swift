import Foundation
import Network
import Observation

/// "Is the server plausibly reachable" — enough to decide whether to try a push, not a promise.
/// Also observes VPN / tunnel interface changes (e.g. Tailscale `utun` coming up after phone wake)
/// so FastCulli reconnects and resumes without manual retries.
@MainActor
@Observable
final class Reachability {
    private(set) var isOnline = true
    private(set) var isExpensive = false
    /// Low Data Mode.
    private(set) var isConstrained = false
    /// True when the active path routes over a VPN / tunnel interface (such as Tailscale).
    private(set) var usesVPN = false

    private let monitor = NWPathMonitor()
    private var started = false
    private var interfaceFingerprint = ""
    /// Called when the network comes back OR a VPN / new interface activates.
    var onRegained: (() -> Void)?
    /// Called after any of the values moved; `DeviceNetworkStatus` listens here.
    var onChange: (() -> Void)?

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let online = path.status == .satisfied
                let vpn = path.usesInterfaceType(.other)
                    || path.availableInterfaces.contains { $0.type == .other }
                let fingerprint = path.availableInterfaces.map(\.name).sorted().joined(separator: ",")
                let hadFingerprint = !self.interfaceFingerprint.isEmpty
                let vpnActivated = online && vpn && !self.usesVPN
                let interfacesChanged = online && hadFingerprint && fingerprint != self.interfaceFingerprint
                let regained = (online && !self.isOnline) || vpnActivated || interfacesChanged
                let changed = online != self.isOnline
                    || path.isExpensive != self.isExpensive
                    || path.isConstrained != self.isConstrained
                    || vpn != self.usesVPN
                self.isOnline = online
                self.isExpensive = path.isExpensive
                self.isConstrained = path.isConstrained
                self.usesVPN = vpn
                self.interfaceFingerprint = fingerprint
                if changed { self.onChange?() }
                if regained { self.onRegained?() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "\(Bundle.main.bundleIdentifier ?? "com.dacbreakpoint.fastculli").reachability"))
    }

    deinit {
        monitor.cancel()
    }
}
