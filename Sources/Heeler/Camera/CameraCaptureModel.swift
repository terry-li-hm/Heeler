import Foundation
import Observation

/// One cover's pending and completed photos. Reserve a slot at shutter time:
/// the photo output may finish requests in a different order.
@MainActor
@Observable
final class CameraCaptureModel {
    static let limit = 10

    struct Shot: Identifiable {
        let id: Int
        let data: Data
    }

    private struct Slot {
        let id: Int
        var data: Data?
    }

    private var slots: [Slot] = []
    private var nextID = 0

    var shots: [Shot] {
        slots.compactMap { slot in slot.data.map { Shot(id: slot.id, data: $0) } }
    }

    var count: Int { slots.lazy.filter { $0.data != nil }.count }
    var hasPending: Bool { slots.contains { $0.data == nil } }
    var isFull: Bool { slots.count == Self.limit }
    var canAdd: Bool { !slots.isEmpty && !hasPending }

    func reserve() -> Int? {
        guard !isFull else { return nil }
        nextID += 1
        slots.append(Slot(id: nextID))
        return nextID
    }

    /// Returns true only for a successful photo this cover still owns.
    @discardableResult
    func finish(_ id: Int, data: Data?) -> Bool {
        guard let index = slots.firstIndex(where: { $0.id == id && $0.data == nil }) else { return false }
        guard let data, !data.isEmpty else {
            slots.remove(at: index)
            return false
        }
        slots[index].data = data
        return true
    }

    func delete(_ id: Int) {
        slots.removeAll { $0.id == id && $0.data != nil }
    }

    func discard() {
        slots.removeAll()
    }

    func takeForComposer() -> [Data] {
        guard canAdd else { return [] }
        let photos = shots.map(\.data)
        discard()
        return photos
    }
}
