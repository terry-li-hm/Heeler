import Foundation
import Testing

@testable import Heeler

@MainActor
struct CameraCaptureModelTests {
    @Test func addPreservesShutterOrderAndWipesTheBurst() throws {
        let model = CameraCaptureModel()
        let first = try #require(model.reserve())
        let second = try #require(model.reserve())
        let third = try #require(model.reserve())

        model.finish(third, data: Data([3]))
        model.finish(first, data: Data([1]))
        #expect(model.shots.map(\.id) == [first, third])
        #expect(!model.canAdd)
        #expect(model.takeForComposer().isEmpty)

        model.finish(second, data: Data([2]))
        #expect(model.canAdd)
        #expect(model.takeForComposer() == [Data([1]), Data([2]), Data([3])])
        #expect(model.shots.isEmpty)
        #expect(!model.canAdd)
    }

    @Test func limitCountsInFlightShotsAndDeletionFreesASlot() throws {
        let model = CameraCaptureModel()
        let ids = try (1...10).map { _ in try #require(model.reserve()) }
        #expect(model.count == 0)
        #expect(model.isFull)
        #expect(model.reserve() == nil)

        for (index, id) in ids.enumerated() { model.finish(id, data: Data([UInt8(index)])) }
        model.delete(ids[4])
        #expect(model.count == 9)
        #expect(!model.isFull)
        #expect(!model.shots.contains { $0.id == ids[4] })
        #expect(model.reserve() != nil)
    }

    @Test func cancelWipesFinishedAndPendingShotsAndIgnoresLateCallbacks() throws {
        let model = CameraCaptureModel()
        let complete = try #require(model.reserve())
        let pending = try #require(model.reserve())
        model.finish(complete, data: Data([1]))

        model.discard()
        let fresh = try #require(model.reserve())
        #expect(!model.finish(pending, data: Data([2])))
        #expect(model.count == 0)
        model.finish(fresh, data: Data([3]))
        #expect(model.takeForComposer() == [Data([3])])
    }

    @Test func failedCaptureReleasesItsSlot() throws {
        let model = CameraCaptureModel()
        let pending = try #require(model.reserve())
        #expect(!model.finish(pending, data: nil))
        #expect(!model.canAdd)
        #expect(!model.hasPending)
        #expect(model.shots.isEmpty)
        #expect(model.reserve() != nil)
    }
}
