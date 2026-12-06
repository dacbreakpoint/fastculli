#if DEBUG
import Foundation
import Observation

/// A network status a test sets by hand: the train enters the tunnel with `status = .offline`
/// and leaves it with `status = .wifi`, and every observer hears it the way it would hear the
/// device's monitors.
@MainActor
@Observable
final class TestNetworkStatus: NetworkStatusSource {
    var status: NetworkStatus {
        didSet {
            guard status != oldValue else { return }
            for observer in observers { observer(oldValue, status) }
        }
    }

    @ObservationIgnored private var observers: [@MainActor (NetworkStatus, NetworkStatus) -> Void] = []

    init(_ status: NetworkStatus = .wifi) {
        self.status = status
    }

    func observe(_ observer: @escaping @MainActor (NetworkStatus, NetworkStatus) -> Void) {
        observers.append(observer)
    }
}
#endif
