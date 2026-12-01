import Foundation
import Testing
@testable import Movie3DCore

@Suite("FolderScan")
final class FolderScanTests {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("movie3d-folder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        for name in ["b.mkv", "a.mp4", "a_3D_SBS.mp4", ".hidden.mkv", "notes.txt"] {
            FileManager.default.createFile(atPath: root.appendingPathComponent(name).path,
                                           contents: Data())
        }
        FileManager.default.createFile(
            atPath: root.appendingPathComponent("sub/c.mov").path, contents: Data())
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @Test("非递归只扫描当前文件夹")
    func nonRecursive() {
        let paths = FolderScan.candidates(in: root, recursive: false)
            .map { $0.lastPathComponent }
        #expect(paths == ["a.mp4", "b.mkv"])
    }

    @Test("递归扫描子文件夹并排除生成文件")
    func recursive() {
        let paths = FolderScan.candidates(in: root, recursive: true)
            .map { $0.lastPathComponent }
        #expect(paths == ["a.mp4", "b.mkv", "c.mov"])
    }
}
