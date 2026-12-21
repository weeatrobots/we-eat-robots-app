import Foundation
import Testing
@testable import WERCore

/// The data folder's one-time move from its older name (`FocusSprinter`) to `WeEatRobots`.
@Suite struct LegacyHomeTests {
    let support: URL
    let old: URL
    let new: URL
    let fm = FileManager.default

    init() throws {
        support = fm.temporaryDirectory.appendingPathComponent("wer-legacy-\(UUID().uuidString)")
        old = support.appendingPathComponent(Paths.legacyFolderName)
        new = support.appendingPathComponent(Paths.folderName)
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
    }

    private func fillOld() throws {
        try fm.createDirectory(at: old.appendingPathComponent("exports"), withIntermediateDirectories: true)
        try Data("store".utf8).write(to: old.appendingPathComponent("store.sqlite"))
        try Data("day".utf8).write(to: old.appendingPathComponent("exports/2026-12-19.json"))
    }

    private func isLink(_ url: URL) -> Bool {
        (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    @Test func movesTheWholeFolderAndLeavesALink() throws {
        try fillOld()
        #expect(Paths.adoptLegacyHome(in: support) == .moved)
        #expect(try String(contentsOf: new.appendingPathComponent("store.sqlite"), encoding: .utf8) == "store")
        #expect(isLink(old))
        // A reader of the old place (an older build, a script over the exports) finds the same files.
        #expect(try String(contentsOf: old.appendingPathComponent("exports/2026-12-19.json"), encoding: .utf8) == "day")
        // A second start finds the link and moves nothing.
        #expect(Paths.adoptLegacyHome(in: support) == .nothingToMove)
        #expect(fm.fileExists(atPath: new.appendingPathComponent("store.sqlite").path))
    }

    @Test func nothingUnderTheOlderName() {
        #expect(Paths.adoptLegacyHome(in: support) == .nothingToMove)
        #expect(!fm.fileExists(atPath: new.path))
    }

    @Test func anEmptyNewFolderGivesWay() throws {
        try fillOld()
        try fm.createDirectory(at: new, withIntermediateDirectories: true)
        #expect(Paths.adoptLegacyHome(in: support) == .moved)
        #expect(fm.fileExists(atPath: new.appendingPathComponent("store.sqlite").path))
    }

    @Test func twoHomesWithDataAreLeftAlone() throws {
        try fillOld()
        try fm.createDirectory(at: new, withIntermediateDirectories: true)
        try Data("newer".utf8).write(to: new.appendingPathComponent("store.sqlite"))
        #expect(Paths.adoptLegacyHome(in: support) == .bothExist)
        #expect(!isLink(old))
        #expect(try String(contentsOf: old.appendingPathComponent("store.sqlite"), encoding: .utf8) == "store")
        #expect(try String(contentsOf: new.appendingPathComponent("store.sqlite"), encoding: .utf8) == "newer")
    }
}
