import XCTest
import SwiftTorrent
@testable import ComicViewer

final class TorrentMetadataSeedingTests: XCTestCase {
    func testSeedFileSerializesRapidUpdatesAndPreservesMalformedFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("seeds.json")
        var first = TorrentManager.StoredSeed(infoHash: "a", sourcePath: "a", torrentPath: "a", trackers: [])
        let second = TorrentManager.StoredSeed(infoHash: "b", sourcePath: "b", torrentPath: "b", trackers: [])
        TorrentManager.SeedFile.update(url, entries: [first, second])
        first.paused = true
        TorrentManager.SeedFile.update(url, entries: [first])
        TorrentManager.SeedFile.update(url, removing: "b")
        TorrentManager.SeedFile.flush()
        let saved = try JSONDecoder().decode([TorrentManager.StoredSeed].self, from: Data(contentsOf: url))
        XCTAssertEqual(saved.map(\.infoHash), ["a"])
        XCTAssertEqual(saved.first?.paused, true)
        let corrupt = Data("incomplete".utf8)
        try corrupt.write(to: url)
        TorrentManager.SeedFile.update(url, entries: [first])
        TorrentManager.SeedFile.flush()
        XCTAssertEqual(try Data(contentsOf: url), corrupt)
    }

    func testSeedVerificationRejectsSameLengthReplacementAndRuntimeChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("book.cbz")
        let bytes = Data((0..<600_000).map { UInt8($0 % 251) })
        try bytes.write(to: source)
        let created = try TorrentCreator.create(sourceURL: source, trackers: [], pieceLength: 256 * 1024)
        let verified = try VerifiedSeedContent(info: created.info, sourceURL: source)
        XCTAssertEqual(try verified.block(pieceIndex: 1, begin: 100, length: 16_384),
                       bytes.subdata(in: (256 * 1024 + 100)..<(256 * 1024 + 100 + 16_384)))
        var changed = bytes; changed[10] ^= 0xff
        try changed.write(to: source, options: .atomic)
        XCTAssertFalse(verified.unchanged())
        XCTAssertThrowsError(try verified.block(pieceIndex: 1, begin: 0, length: 100), "Cached bytes must still check source identity")
        XCTAssertThrowsError(try VerifiedSeedContent(info: created.info, sourceURL: source), "Same byte count does not prove torrent identity")
        try bytes.write(to: source, options: .atomic)
        XCTAssertNoThrow(try VerifiedSeedContent(info: created.info, sourceURL: source))
    }

    func testSeedPieceSpanningFilesAndMovedDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("collection")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let a = Data(repeating: 0x41, count: 180_000), b = Data(repeating: 0x42, count: 180_000)
        try a.write(to: directory.appendingPathComponent("a.cbz"))
        try b.write(to: directory.appendingPathComponent("b.cbz"))
        let created = try TorrentCreator.create(sourceURL: directory, trackers: [], pieceLength: 256 * 1024)
        let movedParent = root.appendingPathComponent("moved")
        try FileManager.default.createDirectory(at: movedParent, withIntermediateDirectories: true)
        let moved = movedParent.appendingPathComponent("collection")
        try FileManager.default.moveItem(at: directory, to: moved)
        let verified = try VerifiedSeedContent(info: created.info, sourceURL: moved)
        XCTAssertEqual(try verified.block(pieceIndex: 0, begin: 175_000, length: 10_000),
                       Data(repeating: 0x41, count: 5_000) + Data(repeating: 0x42, count: 5_000))
        try Data(repeating: 0x43, count: b.count).write(to: moved.appendingPathComponent("b.cbz"))
        XCTAssertThrowsError(try verified.block(pieceIndex: 0, begin: 175_000, length: 10_000))
    }

    @MainActor func testServerPausesChangedSeedBeforeAdvertisingItAgain() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("book.cbz")
        try Data(repeating: 0x41, count: 100_000).write(to: source)
        let created = try TorrentCreator.create(sourceURL: source, trackers: [])
        let server = TorrentSeedServer()
        var changedHash: String?
        server.onSourceChanged = { changedHash = $0 }
        try await server.addSeed(info: created.info, sourceURL: source, metadata: created.infoDictionaryData)
        try Data(repeating: 0x42, count: 100_000).write(to: source, options: .atomic)
        await server.recheckSources()
        XCTAssertEqual(changedHash, created.info.infoHash.description)
        XCTAssertFalse(server.isRunning)
        do {
            try await server.addSeed(info: created.info, sourceURL: source, metadata: created.infoDictionaryData)
            XCTFail("Changed source was accepted")
        } catch { }
    }

    func testExtractsExactInfoDictionaryFromTorrent() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ComicViewerTorrentMetadataTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("Test Comic.cbz")
        try Data((0..<900_000).map { UInt8($0 % 251) }).write(to: source)

        let result = try TorrentCreator.create(
            sourceURL: source,
            trackers: [],
            pieceLength: 256 * 1024
        )

        let extracted = try TorrentMetadataWire.extractInfoDictionary(
            from: result.data,
            matching: result.info.infoHash
        )

        XCTAssertEqual(extracted, result.infoDictionaryData)
        XCTAssertEqual(InfoHash.v1(from: extracted), result.info.infoHash)
    }

    func testExtendedHandshakeAdvertisesUtMetadataAndSize() throws {
        let payload = TorrentMetadataWire.extendedHandshake(metadataSize: 12_345)
        let value = try BencodeDecoder().decode(payload)
        let wireMessage = PeerMessage.extended(
            id: TorrentMetadataWire.handshakeExtensionID,
            payload: payload
        ).encode()
        let decodedWireMessage = try PeerMessage.decode(
            from: Data(wireMessage.dropFirst(4))
        )

        XCTAssertEqual(
            decodedWireMessage,
            .extended(id: TorrentMetadataWire.handshakeExtensionID, payload: payload)
        )

        XCTAssertEqual(
            value["m"]?["ut_metadata"]?.integerValue,
            Int64(TorrentMetadataWire.localExtensionID)
        )
        XCTAssertEqual(value["metadata_size"]?.integerValue, 12_345)
    }

    func testMetadataRequestAndResponseUseBep9WireFormat() throws {
        let request = BencodeEncoder().encode(.dictionary([
            (key: Data("msg_type".utf8), value: .integer(0)),
            (key: Data("piece".utf8), value: .integer(1))
        ]))

        XCTAssertEqual(TorrentMetadataWire.metadataRequestPiece(from: request), 1)

        let metadata = Data((0..<20_000).map { UInt8($0 % 251) })
        let payload = try XCTUnwrap(
            TorrentMetadataWire.metadataResponse(piece: 1, metadata: metadata)
        )

        let (header, range) = try BencodeDecoder().decodeWithRange(payload)
        XCTAssertEqual(header["msg_type"]?.integerValue, 1)
        XCTAssertEqual(header["piece"]?.integerValue, 1)
        XCTAssertEqual(header["total_size"]?.integerValue, Int64(metadata.count))
        XCTAssertEqual(
            Data(payload.dropFirst(range.upperBound)),
            Data(metadata.dropFirst(TorrentMetadataWire.metadataPieceSize))
        )
    }
}
