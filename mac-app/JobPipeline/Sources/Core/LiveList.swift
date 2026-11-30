import Foundation
import SwiftUI
import GRDB

/// Lazily observed collection for a single screen: nil until the first value arrives (drives skeletons).
@MainActor @Observable
final class LiveList<T: Sendable> {
    var items: [T]?
    var failure: String?
    func observe(_ model: AppModel, _ observation: ValueObservation<ValueReducers.Fetch<[T]>>) async {
        guard let pool = model.pool else { return }
        do {
            for try await v in observation.values(in: pool) {
                if model.pendingWrites > 0 { continue }
                animate(.smooth(duration: 0.3)) { items = v }
                failure = nil
            }
        } catch { failure = error.localizedDescription }
    }
}
