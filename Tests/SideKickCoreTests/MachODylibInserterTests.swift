import XCTest
@testable import SideKickCore

final class MachODylibInserterTests: XCTestCase {
    // Builds a minimal little-endian 64-bit Mach-O with one __TEXT segment, one section whose
    // file data starts at `textSectionOffset`, and `padding` bytes of zero after the load
    // commands. No real code; just enough header for the inserter to parse and patch.
    private func makeThinMachO(padding: Int, textSectionOffset: Int = 0, existingDylib: String? = nil) -> Data {
        let headerSize = 32
        var commands = Data()

        // LC_SEGMENT_64 (__TEXT) with one section.
        let segSize = 72 + 80
        var seg = Data()
        seg.appendUInt32(0x19)                       // cmd LC_SEGMENT_64
        seg.appendUInt32(UInt32(segSize))            // cmdsize
        seg.append(segmentName("__TEXT"))            // segname[16]
        seg.appendUInt64(0)                          // vmaddr
        seg.appendUInt64(0)                          // vmsize
        seg.appendUInt64(0)                          // fileoff
        seg.appendUInt64(0)                          // filesize
        seg.appendUInt32(0)                          // maxprot
        seg.appendUInt32(0)                          // initprot
        seg.appendUInt32(1)                          // nsects
        seg.appendUInt32(0)                          // flags
        // section_64
        seg.append(segmentName("__text"))            // sectname[16]
        seg.append(segmentName("__TEXT"))            // segname[16]
        seg.appendUInt64(0)                          // addr
        seg.appendUInt64(0)                          // size
        seg.appendUInt32(UInt32(textSectionOffset))  // offset
        seg.appendUInt32(0)                          // align
        seg.appendUInt32(0)                          // reloff
        seg.appendUInt32(0)                          // nreloc
        seg.appendUInt32(0)                          // flags
        seg.appendUInt32(0); seg.appendUInt32(0); seg.appendUInt32(0) // reserved1/2/3
        commands.append(seg)

        if let existingDylib {
            let pathBytes = Array(existingDylib.utf8)
            let raw = 24 + pathBytes.count + 1
            let size = (raw + 7) & ~7
            var cmd = Data()
            cmd.appendUInt32(0x0c)                   // LC_LOAD_DYLIB
            cmd.appendUInt32(UInt32(size))
            cmd.appendUInt32(24)                     // name offset
            cmd.appendUInt32(2)
            cmd.appendUInt32(0)
            cmd.appendUInt32(0)
            cmd.append(contentsOf: pathBytes)
            cmd.append(0)
            while cmd.count < size { cmd.append(0) }
            commands.append(cmd)
        }

        let ncmds = existingDylib == nil ? 1 : 2
        var header = Data()
        header.appendUInt32(0xfeedfacf)              // MH_MAGIC_64
        header.appendUInt32(0x0100000c)              // cputype arm64
        header.appendUInt32(0)                       // cpusubtype
        header.appendUInt32(2)                       // filetype MH_EXECUTE
        header.appendUInt32(UInt32(ncmds))
        header.appendUInt32(UInt32(commands.count))  // sizeofcmds
        header.appendUInt32(0)                       // flags
        header.appendUInt32(0)                       // reserved

        var data = header + commands
        data.append(Data(repeating: 0, count: padding))
        // Mimic section data living right after the padding when offset is set.
        if textSectionOffset > data.count {
            data.append(Data(repeating: 0xAB, count: textSectionOffset - data.count))
        }
        XCTAssertEqual(data.count, max(headerSize + commands.count + padding, textSectionOffset))
        return data
    }

    func testInsertsLoadCommandWhenThereIsPadding() throws {
        let data = makeThinMachO(padding: 256)
        let outcome = try MachODylibInserter.insert(dylibPath: "@executable_path/Frameworks/Lib.dylib", into: data)
        guard case .inserted(let patched) = outcome else { return XCTFail("expected insertion") }
        XCTAssertEqual(patched.count, data.count, "file size must not change")
        // ncmds went from 1 to 2.
        XCTAssertEqual(patched[patched.startIndex + 16], 2)
        // A second insert of the same path is a no-op.
        XCTAssertEqual(try MachODylibInserter.insert(dylibPath: "@executable_path/Frameworks/Lib.dylib", into: patched), .alreadyPresent)
    }

    func testAlreadyPresentWhenDylibExists() throws {
        let path = "@executable_path/Frameworks/Lib.dylib"
        let data = makeThinMachO(padding: 256, existingDylib: path)
        XCTAssertEqual(try MachODylibInserter.insert(dylibPath: path, into: data), .alreadyPresent)
    }

    func testFailsWithoutRoomInsteadOfCorrupting() throws {
        // Section data starts right after the load commands, so there is no padding to use.
        let data = makeThinMachO(padding: 0, textSectionOffset: 32 + 152)
        XCTAssertThrowsError(try MachODylibInserter.insert(dylibPath: "@executable_path/Frameworks/Lib.dylib", into: data)) { error in
            guard case MachODylibInserter.InsertError.noLoadCommandRoom = error else { return XCTFail("expected noLoadCommandRoom, got \(error)") }
        }
    }

    func testRemoveUndoesInsertByteForByte() throws {
        let path = "@executable_path/Frameworks/Lib.dylib"
        let original = makeThinMachO(padding: 256)
        guard case .inserted(let patched) = try MachODylibInserter.insert(dylibPath: path, into: original) else {
            return XCTFail("expected insertion")
        }
        guard case .removed(let restored) = try MachODylibInserter.remove(dylibPath: path, from: patched) else {
            return XCTFail("expected removal")
        }
        XCTAssertEqual(restored, original, "insert then remove must return the exact original bytes")
    }

    func testRemoveIsNoOpWhenAbsent() throws {
        let data = makeThinMachO(padding: 256)
        XCTAssertEqual(try MachODylibInserter.remove(dylibPath: "@executable_path/Frameworks/Missing.dylib", from: data), .notPresent)
    }

    func testRejectsNonMachO() {
        XCTAssertThrowsError(try MachODylibInserter.insert(dylibPath: "x", into: Data([0, 1, 2, 3, 4, 5, 6, 7])))
    }

    func testInsertsIntoEveryFatSlice() throws {
        let slice = makeThinMachO(padding: 256)
        // Two identical slices in a big-endian fat wrapper, each 4KB-aligned.
        let align = 0x4000
        let slice0 = align
        let slice1 = align + ((slice.count + align - 1) & ~(align - 1))
        var fat = Data()
        fat.appendUInt32BE(0xcafebabe)               // FAT_MAGIC
        fat.appendUInt32BE(2)                         // nfat_arch
        func arch(cpu: UInt32, offset: Int) {
            fat.appendUInt32BE(cpu)                   // cputype
            fat.appendUInt32BE(0)                     // cpusubtype
            fat.appendUInt32BE(UInt32(offset))        // offset
            fat.appendUInt32BE(UInt32(slice.count))   // size
            fat.appendUInt32BE(14)                    // align
        }
        arch(cpu: 0x0100000c, offset: slice0)
        arch(cpu: 0x0100000c | 0x02000000, offset: slice1)
        while fat.count < slice0 { fat.append(0) }
        fat.append(slice)
        while fat.count < slice1 { fat.append(0) }
        fat.append(slice)

        let outcome = try MachODylibInserter.insert(dylibPath: "@executable_path/Frameworks/Lib.dylib", into: fat)
        guard case .inserted(let patched) = outcome else { return XCTFail("expected insertion") }
        XCTAssertEqual(patched.count, fat.count)
        XCTAssertEqual(patched[patched.startIndex + slice0 + 16], 2, "first slice ncmds")
        XCTAssertEqual(patched[patched.startIndex + slice1 + 16], 2, "second slice ncmds")
    }

    private func segmentName(_ name: String) -> Data {
        var data = Data(name.utf8)
        while data.count < 16 { data.append(0) }
        return data.prefix(16)
    }
}

private extension Data {
    mutating func appendUInt32(_ value: UInt32) {
        append(UInt8(value & 0xff)); append(UInt8((value >> 8) & 0xff))
        append(UInt8((value >> 16) & 0xff)); append(UInt8((value >> 24) & 0xff))
    }
    mutating func appendUInt32BE(_ value: UInt32) {
        append(UInt8((value >> 24) & 0xff)); append(UInt8((value >> 16) & 0xff))
        append(UInt8((value >> 8) & 0xff)); append(UInt8(value & 0xff))
    }
    mutating func appendUInt64(_ value: UInt64) {
        appendUInt32(UInt32(value & 0xffffffff)); appendUInt32(UInt32(value >> 32))
    }
}
