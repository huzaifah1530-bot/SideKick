import Foundation

/// Adds an `LC_LOAD_DYLIB` command to a Mach-O so the app loads an injected library at launch.
/// This is how sideload tweaks attach to an app. The command is written into the zero padding
/// after the existing load commands, so the file never grows and fat-slice offsets stay valid.
/// If there is no padding room, insertion fails rather than corrupting the binary.
///
/// Handles thin and fat (multi-arch) Mach-O, little- and big-endian, 32- and 64-bit. Pure byte
/// math with bounds checks throughout so it can be unit tested without a device. Needs device
/// testing for the end-to-end result.
enum MachODylibInserter {
    enum InsertError: Error, Equatable {
        case notMachO
        case truncated
        case noLoadCommandRoom(arch: String)
        case pathTooLong
    }

    enum Outcome: Equatable {
        /// The library path was added to every slice. Carries the patched file.
        case inserted(Data)
        /// Every slice already loads this path; the file is unchanged.
        case alreadyPresent
    }

    enum RemoveOutcome: Equatable {
        /// The command was removed from at least one slice. Carries the patched file.
        case removed(Data)
        /// No slice loaded this path; the file is unchanged.
        case notPresent
    }

    // Mach-O constants (kept local so the type stays pure and testable).
    private static let fatMagic: UInt32 = 0xcafebabe
    private static let fatMagic64: UInt32 = 0xcafebabf
    private static let machoMagic32: UInt32 = 0xfeedface
    private static let machoMagic64: UInt32 = 0xfeedfacf
    private static let lcLoadDylib: UInt32 = 0x0c
    private static let lcLoadWeakDylib: UInt32 = 0x8000_0018
    private static let lcReexportDylib: UInt32 = 0x8000_001f
    private static let lcSegment32: UInt32 = 0x01
    private static let lcSegment64: UInt32 = 0x19

    /// Inserts `dylibPath` (for example `@executable_path/Frameworks/Lib.dylib`) into `machO`.
    static func insert(dylibPath: String, into machO: Data) throws -> Outcome {
        guard dylibPath.utf8.count < 1024 else { throw InsertError.pathTooLong }
        var data = machO
        guard data.count >= 8 else { throw InsertError.truncated }

        // The fat header is always big-endian on disk, so read it byte-swapped from a LE host.
        let fatBig = data.readUInt32(at: 0, swapped: true)
        if fatBig == fatMagic || fatBig == fatMagic64 {
            return try insertIntoFat(&data, is64: fatBig == fatMagic64, dylibPath: dylibPath)
        }
        let magle = data.readUInt32(at: 0, swapped: false)
        let swapped = (magle == machoMagic32.byteSwapped) || (magle == machoMagic64.byteSwapped)
        let magic = data.readUInt32(at: 0, swapped: swapped)
        guard magic == machoMagic32 || magic == machoMagic64 else { throw InsertError.notMachO }
        let changed = try insertIntoSlice(&data, sliceOffset: 0, sliceLimit: data.count,
                                          swapped: swapped, is64: magic == machoMagic64, dylibPath: dylibPath, arch: "thin")
        return changed ? .inserted(data) : .alreadyPresent
    }

    /// Whether any slice already loads `dylibPath`. `Data` is a value type, so the probe below
    /// inspects a copy and leaves `machO` untouched.
    static func contains(dylibPath: String, in machO: Data) -> Bool {
        if case .removed = (try? remove(dylibPath: dylibPath, from: machO)) ?? .notPresent { return true }
        return false
    }

    /// Removes any `LC_LOAD_DYLIB`/weak/reexport command loading `dylibPath`. Compacts the load
    /// commands in place and zeroes the freed tail, so the file size never changes.
    static func remove(dylibPath: String, from machO: Data) throws -> RemoveOutcome {
        var data = machO
        guard data.count >= 8 else { throw InsertError.truncated }
        let fatBig = data.readUInt32(at: 0, swapped: true)
        if fatBig == fatMagic || fatBig == fatMagic64 {
            let is64 = fatBig == fatMagic64
            let nArch = Int(data.readUInt32(at: 4, swapped: true))
            let archSize = is64 ? 32 : 20
            var anyChange = false
            for index in 0..<nArch {
                let base = 8 + index * archSize
                let offset = is64 ? Int(data.readUInt64(at: base + 8, swapped: true)) : Int(data.readUInt32(at: base + 8, swapped: true))
                let size = is64 ? Int(data.readUInt64(at: base + 16, swapped: true)) : Int(data.readUInt32(at: base + 12, swapped: true))
                guard offset >= 0, size >= 8, offset + size <= data.count else { throw InsertError.truncated }
                let sliceMagLE = data.readUInt32(at: offset, swapped: false)
                let swapped = (sliceMagLE == machoMagic32.byteSwapped) || (sliceMagLE == machoMagic64.byteSwapped)
                let magic = data.readUInt32(at: offset, swapped: swapped)
                guard magic == machoMagic32 || magic == machoMagic64 else { throw InsertError.notMachO }
                if try removeFromSlice(&data, sliceOffset: offset, sliceLimit: offset + size, swapped: swapped, is64: magic == machoMagic64, dylibPath: dylibPath) {
                    anyChange = true
                }
            }
            return anyChange ? .removed(data) : .notPresent
        }
        let magle = data.readUInt32(at: 0, swapped: false)
        let swapped = (magle == machoMagic32.byteSwapped) || (magle == machoMagic64.byteSwapped)
        let magic = data.readUInt32(at: 0, swapped: swapped)
        guard magic == machoMagic32 || magic == machoMagic64 else { throw InsertError.notMachO }
        let changed = try removeFromSlice(&data, sliceOffset: 0, sliceLimit: data.count, swapped: swapped, is64: magic == machoMagic64, dylibPath: dylibPath)
        return changed ? .removed(data) : .notPresent
    }

    private static func removeFromSlice(_ data: inout Data, sliceOffset: Int, sliceLimit: Int,
                                        swapped: Bool, is64: Bool, dylibPath: String) throws -> Bool {
        let headerSize = is64 ? 32 : 28
        guard sliceOffset + headerSize <= sliceLimit else { throw InsertError.truncated }
        let ncmds = Int(data.readUInt32(at: sliceOffset + 16, swapped: swapped))
        let sizeofcmds = Int(data.readUInt32(at: sliceOffset + 20, swapped: swapped))
        let commandsStart = sliceOffset + headerSize
        let commandsEnd = commandsStart + sizeofcmds
        guard commandsEnd <= sliceLimit else { throw InsertError.truncated }

        var cursor = commandsStart
        for _ in 0..<ncmds {
            guard cursor + 8 <= commandsEnd else { throw InsertError.truncated }
            let cmd = data.readUInt32(at: cursor, swapped: swapped)
            let cmdSize = Int(data.readUInt32(at: cursor + 4, swapped: swapped))
            guard cmdSize >= 8, cursor + cmdSize <= commandsEnd else { throw InsertError.truncated }
            if cmd == lcLoadDylib || cmd == lcLoadWeakDylib || cmd == lcReexportDylib {
                let nameOffset = Int(data.readUInt32(at: cursor + 8, swapped: swapped))
                if nameOffset >= 8, cursor + nameOffset <= cursor + cmdSize,
                   readCString(data, start: cursor + nameOffset, limit: cursor + cmdSize) == dylibPath {
                    // Shift the following commands up over this one, then zero the freed tail.
                    let tailStart = cursor + cmdSize
                    for index in tailStart..<commandsEnd {
                        data[data.startIndex + index - cmdSize] = data[data.startIndex + index]
                    }
                    for index in (commandsEnd - cmdSize)..<commandsEnd {
                        data[data.startIndex + index] = 0
                    }
                    data.writeUInt32(UInt32(ncmds - 1), at: sliceOffset + 16, swapped: swapped)
                    data.writeUInt32(UInt32(sizeofcmds - cmdSize), at: sliceOffset + 20, swapped: swapped)
                    return true
                }
            }
            cursor += cmdSize
        }
        return false
    }

    /// Fat header and arch table are always big-endian, so reads here swap on a little-endian host.
    private static func insertIntoFat(_ data: inout Data, is64: Bool, dylibPath: String) throws -> Outcome {
        let nArch = Int(data.readUInt32(at: 4, swapped: true))
        let fatHeaderSize = 8
        let archSize = is64 ? 32 : 20
        guard data.count >= fatHeaderSize + nArch * archSize else { throw InsertError.truncated }
        var anyChange = false
        for index in 0..<nArch {
            let base = fatHeaderSize + index * archSize
            let offset: Int
            let size: Int
            if is64 {
                offset = Int(data.readUInt64(at: base + 8, swapped: true))
                size = Int(data.readUInt64(at: base + 16, swapped: true))
            } else {
                offset = Int(data.readUInt32(at: base + 8, swapped: true))
                size = Int(data.readUInt32(at: base + 12, swapped: true))
            }
            guard offset >= 0, size >= 8, offset + size <= data.count else { throw InsertError.truncated }
            let sliceMagLE = data.readUInt32(at: offset, swapped: false)
            let swapped = (sliceMagLE == machoMagic32.byteSwapped) || (sliceMagLE == machoMagic64.byteSwapped)
            let magic = data.readUInt32(at: offset, swapped: swapped)
            guard magic == machoMagic32 || magic == machoMagic64 else { throw InsertError.notMachO }
            if try insertIntoSlice(&data, sliceOffset: offset, sliceLimit: offset + size,
                                   swapped: swapped, is64: magic == machoMagic64, dylibPath: dylibPath, arch: "slice \(index)") {
                anyChange = true
            }
        }
        return anyChange ? .inserted(data) : .alreadyPresent
    }

    /// Returns true if the command was added, false if this slice already loads the path.
    private static func insertIntoSlice(_ data: inout Data, sliceOffset: Int, sliceLimit: Int,
                                        swapped: Bool, is64: Bool, dylibPath: String, arch: String) throws -> Bool {
        let headerSize = is64 ? 32 : 28
        guard sliceOffset + headerSize <= sliceLimit else { throw InsertError.truncated }
        let ncmds = Int(data.readUInt32(at: sliceOffset + 16, swapped: swapped))
        let sizeofcmds = Int(data.readUInt32(at: sliceOffset + 20, swapped: swapped))
        let commandsStart = sliceOffset + headerSize
        let commandsEnd = commandsStart + sizeofcmds
        guard commandsEnd <= sliceLimit else { throw InsertError.truncated }

        // Walk the load commands: detect an existing load of this path, and find the lowest
        // __TEXT section file offset, which is where the load-command padding must end.
        var cursor = commandsStart
        var minSectionOffset = Int.max
        for _ in 0..<ncmds {
            guard cursor + 8 <= commandsEnd else { throw InsertError.truncated }
            let cmd = data.readUInt32(at: cursor, swapped: swapped)
            let cmdSize = Int(data.readUInt32(at: cursor + 4, swapped: swapped))
            guard cmdSize >= 8, cursor + cmdSize <= commandsEnd else { throw InsertError.truncated }

            if cmd == lcLoadDylib || cmd == lcLoadWeakDylib || cmd == lcReexportDylib {
                let nameOffset = Int(data.readUInt32(at: cursor + 8, swapped: swapped))
                if nameOffset >= 8, cursor + nameOffset <= cursor + cmdSize,
                   readCString(data, start: cursor + nameOffset, limit: cursor + cmdSize) == dylibPath {
                    return false
                }
            }
            if cmd == lcSegment64 || cmd == lcSegment32 {
                let name = readSegmentName(data, at: cursor + 8)
                if name == "__TEXT" {
                    let nsects = Int(data.readUInt32(at: cursor + (is64 ? 64 : 48), swapped: swapped))
                    let sectSize = is64 ? 80 : 68
                    let offsetField = is64 ? 48 : 40
                    var sectCursor = cursor + (is64 ? 72 : 56)
                    for _ in 0..<nsects {
                        guard sectCursor + sectSize <= commandsEnd else { break }
                        let sectOffset = Int(data.readUInt32(at: sectCursor + offsetField, swapped: swapped))
                        if sectOffset > 0 { minSectionOffset = min(minSectionOffset, sectOffset) }
                        sectCursor += sectSize
                    }
                }
            }
            cursor += cmdSize
        }

        // New command: dylib_command header (24 bytes) + null-terminated path, padded to 8.
        let pathBytes = Array(dylibPath.utf8)
        let rawSize = 24 + pathBytes.count + 1
        let newCmdSize = (rawSize + 7) & ~7
        // Section file offsets are slice-relative. With no section found, the whole remaining
        // slice is the ceiling; the zero-padding check below still guards against overwriting data.
        let roomEnd = minSectionOffset == Int.max ? sliceLimit : (sliceOffset + minSectionOffset)
        guard commandsEnd + newCmdSize <= roomEnd else { throw InsertError.noLoadCommandRoom(arch: arch) }
        // The room we write into must be zero padding, never real data.
        for byte in commandsEnd..<(commandsEnd + newCmdSize) where data[data.startIndex + byte] != 0 {
            throw InsertError.noLoadCommandRoom(arch: arch)
        }

        data.writeUInt32(lcLoadDylib, at: commandsEnd, swapped: swapped)
        data.writeUInt32(UInt32(newCmdSize), at: commandsEnd + 4, swapped: swapped)
        data.writeUInt32(24, at: commandsEnd + 8, swapped: swapped)          // name offset
        data.writeUInt32(2, at: commandsEnd + 12, swapped: swapped)          // timestamp
        data.writeUInt32(0, at: commandsEnd + 16, swapped: swapped)          // current_version
        data.writeUInt32(0, at: commandsEnd + 20, swapped: swapped)          // compatibility_version
        for (index, byte) in pathBytes.enumerated() { data[data.startIndex + commandsEnd + 24 + index] = byte }

        data.writeUInt32(UInt32(ncmds + 1), at: sliceOffset + 16, swapped: swapped)
        data.writeUInt32(UInt32(sizeofcmds + newCmdSize), at: sliceOffset + 20, swapped: swapped)
        return true
    }

    private static func readSegmentName(_ data: Data, at start: Int) -> String {
        readCString(data, start: start, limit: start + 16)
    }

    private static func readCString(_ data: Data, start: Int, limit: Int) -> String {
        var bytes = [UInt8]()
        var index = start
        while index < limit {
            let byte = data[data.startIndex + index]
            if byte == 0 { break }
            bytes.append(byte)
            index += 1
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

private extension Data {
    func readUInt32(at offset: Int, swapped: Bool) -> UInt32 {
        let base = startIndex + offset
        let value = UInt32(self[base]) | (UInt32(self[base + 1]) << 8) | (UInt32(self[base + 2]) << 16) | (UInt32(self[base + 3]) << 24)
        return swapped ? value.byteSwapped : value
    }

    func readUInt64(at offset: Int, swapped: Bool) -> UInt64 {
        let lo = UInt64(readUInt32(at: offset, swapped: false))
        let hi = UInt64(readUInt32(at: offset + 4, swapped: false))
        let value = lo | (hi << 32)
        return swapped ? value.byteSwapped : value
    }

    mutating func writeUInt32(_ value: UInt32, at offset: Int, swapped: Bool) {
        let v = swapped ? value.byteSwapped : value
        let base = startIndex + offset
        self[base] = UInt8(v & 0xff)
        self[base + 1] = UInt8((v >> 8) & 0xff)
        self[base + 2] = UInt8((v >> 16) & 0xff)
        self[base + 3] = UInt8((v >> 24) & 0xff)
    }
}
