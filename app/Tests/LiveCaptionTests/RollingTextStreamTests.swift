import XCTest
@testable import LiveCaption

final class RollingTextStreamTests: XCTestCase {
    func testKeepsOnlyLatestFinalizedChunkPlusLivePending() {
        let stream = RollingTextStream(fontSize: 26)
        stream.appendFinal("First sentence from ten seconds ago.", seq: 1, now: 10.0)
        stream.setPending("Second sentence arriving", seq: 2)
        XCTAssertEqual(stream.committedChunks.map(\.seq), [1])
        XCTAssertTrue(stream.hasPending)

        // Finalizing seq 2 replaces seq 1 so older history doesn't pile up.
        stream.appendFinal("Second sentence arriving cleanly now.", seq: 2, now: 12.5)
        XCTAssertEqual(stream.committedChunks.map(\.seq), [2])
        XCTAssertFalse(stream.hasPending)

        // Incoming seq 3 streams right after finalized seq 2.
        stream.setPending("Third live", seq: 3)
        XCTAssertEqual(stream.committedChunks.map(\.seq), [2])
        XCTAssertTrue(stream.hasPending)
    }

    func testBriefFinalizedChunkPreservesPreviousContextWithinWordCap() {
        let stream = RollingTextStream(fontSize: 26)
        stream.appendFinal("This is a short lead sentence.", seq: 1, now: 10.0)
        // A 1-word interjection shouldn't wipe out the sentence the user is still reading.
        stream.appendFinal("Effectivement.", seq: 2, now: 11.0)
        XCTAssertEqual(stream.committedChunks.map(\.seq), [1, 2])

        // Once a full new chunk finalizes, only the latest chunk remains.
        stream.appendFinal("There are positive aspects to this.", seq: 3, now: 13.0)
        XCTAssertEqual(stream.committedChunks.map(\.seq), [3])
    }

    func testStaleProvisionalNeverOverwritesFinalizedChunk() {
        let stream = RollingTextStream(fontSize: 26)
        stream.appendFinal("Finalized translation text.", seq: 5, now: 20.0)
        stream.setPending("Late provisional for seq 5", seq: 5)
        XCTAssertFalse(stream.hasPending)

        stream.setPending("Fresh provisional for seq 6", seq: 6)
        XCTAssertTrue(stream.hasPending)
    }

    func testActiveAndIdleExpirationDropStaleFinalizedChunks() {
        let stream = RollingTextStream(fontSize: 26)
        stream.activeChunkLifetime = 4.5
        stream.idleChunkLifetime = 6.0

        stream.appendFinal("Recent finalized sentence here.", seq: 1, now: 100.0)
        stream.setPending("Next sentence streaming", seq: 2)

        // Still fresh while actively speaking at t = 104.0.
        XCTAssertFalse(stream.pruneExpired(now: 104.0))
        XCTAssertEqual(stream.committedChunks.map(\.seq), [1])

        // Expires once past activeChunkLifetime (4.5s) while pending keeps streaming.
        XCTAssertTrue(stream.pruneExpired(now: 104.6))
        XCTAssertTrue(stream.committedChunks.isEmpty)
        XCTAssertTrue(stream.hasPending)

        // During silence (no pending), stays up until idleChunkLifetime (6.0s), then clears.
        stream.appendFinal("Final remark before pause.", seq: 2, now: 106.0)
        XCTAssertFalse(stream.pruneExpired(now: 111.5))
        XCTAssertEqual(stream.committedChunks.map(\.seq), [2])
        XCTAssertTrue(stream.pruneExpired(now: 112.1))
        XCTAssertTrue(stream.isEmpty)
    }

    func testTranslationSyncDropsDriftedOldChunksWhilePreventingBlankFlash() {
        let translation = RollingTextStream(fontSize: 24)
        translation.maxCommittedChunks = 3 // simulate wider translation history before sync
        translation.appendFinal("Old Nvidia battery sentence.", seq: 1, now: 10.0)
        translation.appendFinal("Eighty percent of employees are millionaires.", seq: 2, now: 12.0)

        // Source moved on to seq 3, while translator hasn't finished seq 3 yet:
        // seq 1 drops immediately, seq 2 stays as a 1-chunk grace bridge (no blank flash).
        XCTAssertTrue(translation.syncMinimumSeq(3))
        XCTAssertEqual(translation.committedChunks.map(\.seq), [2])

        // As soon as translation receives seq 3 provisional, seq 2 drops for exact alignment.
        translation.setPending("Indeed there are positive aspects", seq: 3)
        XCTAssertTrue(translation.syncMinimumSeq(3))
        XCTAssertTrue(translation.committedChunks.isEmpty)
        XCTAssertTrue(translation.hasPending)
    }
}
