import Foundation

/// Typing.swift 只用到这两个 Bus 成员
enum Bus {
    static func log(_ s: String) { print("[bus] \(s)") }
    static func footprintMB() -> Double { 0 }
}

// macOS 的 <os/proc.h> 把 os_proc_available_memory() 标成 iOS-only；
// 同模块同名声明优先于 import os 的不可用声明（swiftc -typecheck 已验证）。
func os_proc_available_memory() -> UInt { 0 }
