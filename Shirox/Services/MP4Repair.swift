import Foundation

/// MP4 files whose `kind` label is written wrong (no version bytes before its text). It only says
/// what a track is for, but FFmpeg gives the whole file up over it, where VLC plays on.
/// Such files are often named ".mkv", so the name says nothing.
enum MP4Repair {
    /// Where the broken labels' names are in the file. Empty for any other kind of file.
    static func brokenLabels(in url: URL) -> [UInt64] {
        guard let file = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? file.close() }
        guard let end = try? file.seekToEnd(), type(at: 0, in: file) == "ftyp" else { return [] }
        return labels(from: 0, to: end, in: file)
    }

    /// Renames the labels to "free", the name of a box players skip. Nothing moves in the file.
    static func hide(_ labels: [UInt64], in url: URL) throws {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        for label in labels {
            try file.seek(toOffset: label)
            try file.write(contentsOf: Data("free".utf8))
        }
    }

    private static func labels(from start: UInt64, to end: UInt64, in file: FileHandle) -> [UInt64] {
        var found: [UInt64] = []
        var box = start
        while box + 8 <= end, let short = number(at: box, bytes: 4, in: file), let type = type(at: box, in: file) {
            var header: UInt64 = 8
            var size = short
            if short == 1 {
                // Too big for four bytes: the size follows the name.
                header = 16
                size = number(at: box + 8, bytes: 8, in: file) ?? 0
            } else if short == 0 {
                size = end - box
            }
            guard size >= header, size <= end - box else { break }
            switch type {
            case "moov", "trak", "udta":
                found += labels(from: box + header, to: box + size, in: file)
            case "kind":
                // The version and flags, which are always zero.
                if size >= header + 4, number(at: box + header, bytes: 4, in: file) != 0 { found.append(box + 4) }
            default:
                break
            }
            box += size
        }
        return found
    }

    private static func type(at box: UInt64, in file: FileHandle) -> String? {
        read(4, at: box + 4, in: file).flatMap { String(data: $0, encoding: .isoLatin1) }
    }

    private static func number(at offset: UInt64, bytes: Int, in file: FileHandle) -> UInt64? {
        read(bytes, at: offset, in: file)?.reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static func read(_ count: Int, at offset: UInt64, in file: FileHandle) -> Data? {
        guard (try? file.seek(toOffset: offset)) != nil,
              let data = try? file.read(upToCount: count), data.count == count else { return nil }
        return data
    }
}
