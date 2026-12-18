import Darwin
import Foundation

/// Pure-Swift wrapper around Darwin's native `swift_demangle` and Itanium C++ `__cxa_demangle`
/// resolved via `dlsym(RTLD_DEFAULT, ...)`, with clean memory cleanup (`free`) and fallback
/// to `MachOFormatHelpers.demangleReadableName`.
public enum SymbolDemangler {
    private typealias SwiftDemangleFn = @convention(c) (
        UnsafePointer<CChar>?,
        Int,
        UnsafeMutablePointer<CChar>?,
        UnsafeMutablePointer<Int>?,
        UInt32
    ) -> UnsafeMutablePointer<CChar>?

    private typealias CXADemangleFn = @convention(c) (
        UnsafePointer<CChar>?,
        UnsafeMutablePointer<CChar>?,
        UnsafeMutablePointer<Int>?,
        UnsafeMutablePointer<Int32>?
    ) -> UnsafeMutablePointer<CChar>?

    private static var rtldDefault: UnsafeMutableRawPointer? {
        UnsafeMutableRawPointer(bitPattern: -2)
    }

    private static let swiftDemangleFn: SwiftDemangleFn? = {
        guard let sym = Darwin.dlsym(rtldDefault, "swift_demangle") else {
            return nil
        }
        return unsafeBitCast(sym, to: SwiftDemangleFn.self)
    }()

    private static let cxaDemangleFn: CXADemangleFn? = {
        guard let sym = Darwin.dlsym(rtldDefault, "__cxa_demangle") else {
            return nil
        }
        return unsafeBitCast(sym, to: CXADemangleFn.self)
    }()

    /// Demangles Swift and C++ Itanium symbols via Darwin runtime demanglers, falling back cleanly
    /// to `MachOFormatHelpers.demangleReadableName` when unavailable or unrecognized.
    public static func demangle(_ rawName: String) -> String {
        guard !rawName.isEmpty else { return rawName }

        if isLikelySwiftSymbol(rawName), let swift = demangleSwift(rawName) {
            return swift
        }
        if isLikelyCPPSymbol(rawName), let cpp = demangleCPP(rawName) {
            return cpp
        }
        return MachOFormatHelpers.demangleReadableName(rawName)
    }

    /// Calls `swift_demangle` directly if available in the current process image.
    /// Returns `nil` if the symbol is not a valid Swift mangled name or runtime lookup fails.
    public static func demangleSwift(_ rawName: String) -> String? {
        guard let fn = swiftDemangleFn, !rawName.isEmpty else { return nil }
        if let result = callSwiftDemangle(fn, name: rawName) {
            return result
        }
        if rawName.hasPrefix("_") {
            let trimmed = String(rawName.dropFirst())
            if !trimmed.isEmpty, let result = callSwiftDemangle(fn, name: trimmed) {
                return result
            }
        }
        return nil
    }

    /// Calls `__cxa_demangle` directly for Itanium C++ ABI symbols (`__Z...` or `_Z...`).
    /// Returns `nil` if the symbol is not a valid C++ mangled name or runtime lookup fails.
    public static func demangleCPP(_ rawName: String) -> String? {
        guard let fn = cxaDemangleFn, !rawName.isEmpty else { return nil }
        let candidate: String
        if rawName.hasPrefix("__Z") {
            candidate = String(rawName.dropFirst())
        } else if rawName.hasPrefix("_Z") {
            candidate = rawName
        } else {
            return nil
        }

        var status: Int32 = -1
        let rawPtr: UnsafeMutablePointer<CChar>? = candidate.withCString { cStr in
            fn(cStr, nil, nil, &status)
        }
        guard let rawPtr else { return nil }
        defer { Darwin.free(rawPtr) }
        guard status == 0 else { return nil }
        let demangled = String(cString: rawPtr)
        return demangled.isEmpty ? nil : demangled
    }

    // MARK: - Private Helpers

    private static func callSwiftDemangle(_ fn: SwiftDemangleFn, name: String) -> String? {
        let utf8Length = name.utf8.count
        guard utf8Length > 0, utf8Length <= 16_384 else { return nil }
        let rawPtr: UnsafeMutablePointer<CChar>? = name.withCString { cStr in
            fn(cStr, utf8Length, nil, nil, 0)
        }
        guard let rawPtr else { return nil }
        defer { Darwin.free(rawPtr) }
        let demangled = String(cString: rawPtr)
        guard !demangled.isEmpty, demangled != name else { return nil }
        return demangled
    }

    private static func isLikelySwiftSymbol(_ name: String) -> Bool {
        name.hasPrefix("_$s")
            || name.hasPrefix("$s")
            || name.hasPrefix("_$S")
            || name.hasPrefix("$S")
            || name.hasPrefix("_$e")
            || name.hasPrefix("$e")
            || name.hasPrefix("_T0")
            || name.hasPrefix("__T0")
    }

    private static func isLikelyCPPSymbol(_ name: String) -> Bool {
        name.hasPrefix("__Z") || name.hasPrefix("_Z")
    }
}
