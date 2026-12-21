#!/usr/bin/env swift
import Foundation
import IOKit

// MARK: - SMC param struct (must match the kernel AppleSMC layout: 80 bytes)

struct SMCKeyInfoData {
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
}

struct SMCParamStruct {
    var key: UInt32 = 0
    var vers: (UInt8, UInt8, UInt8, UInt8, UInt16) = (0, 0, 0, 0, 0)
    var pLimitData: (UInt16, UInt16, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0)
    var keyInfo = SMCKeyInfoData()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
         0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

    func bytesArray() -> [UInt8] {
        let m = Mirror(reflecting: bytes)
        return m.children.compactMap { $0.value as? UInt8 }
    }
}

let kSMCHandleYPCEvent: UInt32 = 2
let cmdReadKey: UInt8 = 5
let cmdGetKeyInfo: UInt8 = 9
func fourCharCode(_ s: String) -> UInt32 {
    var r: UInt32 = 0
    for b in s.utf8.prefix(4) { r = (r << 8) | UInt32(b) }
    return r
}

func typeString(_ code: UInt32) -> String {
    let b = withUnsafeBytes(of: code.bigEndian) { Array($0) }
    return String(bytes: b, encoding: .ascii) ?? "????"
}

// Decode only recognized formats. Never substitute zero for a failed read.
func decode(_ type: String, _ bytes: [UInt8]) -> Float? {
    switch (type, bytes.count) {
    case ("flt ", 4):
        let bits = bytes.reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let value = Float(bitPattern: bits)
        return value.isFinite ? value : nil
    case ("sp78", 2):
        let bits = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
        return Float(Int16(bitPattern: bits)) / 256
    case ("ui8 ", 1):
        return Float(bytes[0])
    default:
        return nil
    }
}

if CommandLine.arguments.contains("--self-test") {
    let flt = typeString(0x666c7420)
    precondition(decode(flt, [0x91,0x69,0x66,0x45])?.rounded() == 3687)
    precondition(decode(flt, [0,0,0xfb,0x41]) == 31.375)
    precondition(decode("ui8 ", [2]) == 2)
    precondition(decode("sp78", [42,128]) == 42.5)
    precondition(decode("sp78", [255,128]) == -0.5)
    precondition(decode("????", [0,0,0,0]) == nil)
    precondition(decode(flt, [0,0]) == nil)
    precondition(decode(flt, [0,0,0xc0,0x7f]) == nil)
    print("Probe tests passed")
    exit(0)
}

var conn: io_connect_t = 0
let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
guard service != IO_OBJECT_NULL else { print("AppleSMC missing"); exit(1) }
let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
IOObjectRelease(service)
guard kr == KERN_SUCCESS else { print("open failed", kr); exit(1) }
defer { IOServiceClose(conn) }

func query(_ key: String, info: SMCKeyInfoData? = nil) -> SMCParamStruct? {
    var input = SMCParamStruct()
    input.key = fourCharCode(key)
    input.data8 = info == nil ? cmdGetKeyInfo : cmdReadKey
    if let info { input.keyInfo = info }
    var output = SMCParamStruct()
    let size = MemoryLayout<SMCParamStruct>.size
    var length = size
    let result = IOConnectCallStructMethod(conn, kSMCHandleYPCEvent, &input, size, &output, &length)
    print(key, input.data8, "IOKit", result, "length", length, "result", output.result, "status", output.status)
    guard result == KERN_SUCCESS, length == size, output.result == 0 else { return nil }
    return output
}
let gpuKeys = ["Tg05", "TG0D", "Tg0j", "Tg0U", "Tg0X", "Tg0d", "Tg0g", "Tg1Y", "Tg1c", "Tg1g"]
// Query both casing variants and report the actual metadata. Presence or
// readability alone does not establish that any key accepts writes.
let fanKeys = ["FNum", "Ftst", "F0Md", "F0md", "F0Tg", "F0Ac", "F0Mn", "F0Mx",
               "F1Md", "F1md", "F1Tg", "F1Ac", "F1Mn", "F1Mx"]
let otherKeys = ["F0Ac", "F0Mx", "F1Ac", "F1Mx", "FNum", "Ts0P", "Ts0S", "Tp09", "TCXC", "Tp01", "Tp05", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0T", "Tp0X", "Tp0b", "Tp0f", "Tp0j", "Tp0n", "Tp0r", "Tp0v", "Tp0z", "Tp1h", "Tp1t", "Tp1p", "Tp1l", "TC0D", "TB1T", "TA0P", "PSTR"]
let keys = CommandLine.arguments.contains("--fans-only") ? fanKeys :
    CommandLine.arguments.contains("--gpu-only") ? gpuKeys : otherKeys + gpuKeys
for key in keys {
    guard let info = query(key)?.keyInfo else { continue }
    print(key, typeString(info.dataType), info.dataSize, "attributes", info.dataAttributes)
    guard (1...32).contains(info.dataSize), let data = query(key, info: info) else { continue }
    let bytes = Array(data.bytesArray().prefix(Int(info.dataSize)))
    let value = decode(typeString(info.dataType), bytes)
    print(key, bytes.map { String(format: "%02x", $0) }.joined(), value.map { String($0) } ?? "unsupported or invalid")
}
