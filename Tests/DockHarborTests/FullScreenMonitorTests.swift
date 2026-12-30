import Testing
@testable import DockHarbor

@Test func fullScreenNegativeOnlyOverridesTheQueriedProcess() {
    let sweep: [Int32: Set<UInt32>] = [10: [1, 2], 20: [1, 3]]
    #expect(FullScreenObservation(complete: true).merging(pid: 10, with: sweep) == [1, 3])
    #expect(FullScreenObservation(displays: [4], complete: true).merging(pid: 10, with: sweep) == [1, 3, 4])
    #expect(FullScreenObservation(displays: [4], complete: false).merging(pid: 10, with: sweep) == [1, 2, 3, 4])
}

@Test func fullScreenQueryQueueKeepsOnlyNewestPendingRequest() {
    var queue = LatestFullScreenQuery<Int>()
    let result1 = queue.submit(1)
    #expect(result1 == 1)
    let result2 = queue.submit(2)
    #expect(result2 == nil)
    let result3 = queue.submit(3)
    #expect(result3 == nil)
    let result4 = queue.complete()
    #expect(result4 == 3)
    let result5 = queue.submit(4)
    #expect(result5 == nil)
    queue.clearPending()
    let result6 = queue.complete()
    #expect(result6 == nil)
    let result7 = queue.submit(5)
    #expect(result7 == 5)
    let result8 = queue.complete()
    #expect(result8 == nil)
}
