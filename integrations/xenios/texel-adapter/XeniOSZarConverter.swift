import Darwin
import Foundation

struct XeniOSZarEstimate: Sendable {
    let inputBytes: UInt64
    let estimatedOutputBytes: UInt64
}

struct XeniOSZarProgress: Sendable {
    let bytesWritten: UInt64
    let totalBytes: UInt64
    let filesWritten: UInt32
    let currentPath: String
    let finalizing: Bool
}

struct XeniOSZarConversionResult: Sendable {
    let filesWritten: UInt32
    let bytesWritten: UInt64
    let totalBytes: UInt64
    let storageFull: Bool
}

final class XeniOSZarConverter: @unchecked Sendable {
    enum ConverterError: LocalizedError {
        case missingFramework
        case missingSymbol(String)
        case operationFailed(String)
        case invalidOutput

        var errorDescription: String? {
            switch self {
            case .missingFramework:
                return "The XeniOS framework is not installed in this build."
            case .missingSymbol(let name):
                return "The XeniOS framework is missing \(name)."
            case .operationFailed(let message):
                return message.isEmpty ? "XeniOS could not complete the ZAR operation." : message
            case .invalidOutput:
                return "The output path must use the .zar extension."
            }
        }
    }

    private typealias EstimateFunction = @convention(c) (
        UnsafePointer<CChar>?, UnsafePointer<CChar>?,
        UnsafeMutablePointer<UInt64>?, UnsafeMutablePointer<UInt64>?,
        UnsafeMutablePointer<CChar>?, UInt64
    ) -> Int32

    private typealias ProgressCallback = @convention(c) (
        UInt64, UInt64, UInt32, UnsafePointer<CChar>?, UInt8,
        UnsafeMutableRawPointer?
    ) -> Void

    private typealias CancelCallback = @convention(c) (UnsafeMutableRawPointer?) -> UInt8

    private typealias ConvertFunction = @convention(c) (
        UnsafePointer<CChar>?, UnsafePointer<CChar>?,
        ProgressCallback?, CancelCallback?, UnsafeMutableRawPointer?,
        UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<UInt64>?,
        UnsafeMutablePointer<UInt64>?, UnsafeMutablePointer<UInt8>?,
        UnsafeMutablePointer<CChar>?, UInt64
    ) -> Int32

    private typealias ValidateFunction = @convention(c) (
        UnsafePointer<CChar>?, UnsafeMutablePointer<UInt8>?,
        UnsafeMutablePointer<CChar>?, UInt64
    ) -> Int32

    private final class CallbackContext: @unchecked Sendable {
        let onProgress: @Sendable (XeniOSZarProgress) -> Void
        let isCancelled: @Sendable () -> Bool

        init(
            onProgress: @escaping @Sendable (XeniOSZarProgress) -> Void,
            isCancelled: @escaping @Sendable () -> Bool
        ) {
            self.onProgress = onProgress
            self.isCancelled = isCancelled
        }
    }

    private static let progressTrampoline: ProgressCallback = {
        bytesWritten, totalBytes, filesWritten, currentPath, finalizing, opaqueContext in
        guard let opaqueContext else { return }
        let context = Unmanaged<CallbackContext>.fromOpaque(opaqueContext).takeUnretainedValue()
        let path = currentPath.map { String(cString: $0) } ?? ""
        context.onProgress(
            XeniOSZarProgress(
                bytesWritten: bytesWritten,
                totalBytes: totalBytes,
                filesWritten: filesWritten,
                currentPath: path,
                finalizing: finalizing != 0
            )
        )
    }

    private static let cancelTrampoline: CancelCallback = { opaqueContext in
        guard let opaqueContext else { return 0 }
        let context = Unmanaged<CallbackContext>.fromOpaque(opaqueContext).takeUnretainedValue()
        return context.isCancelled() ? 1 : 0
    }

    private let handle: UnsafeMutableRawPointer
    private let estimateFunction: EstimateFunction
    private let convertFunction: ConvertFunction
    private let validateFunction: ValidateFunction

    init() throws {
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Frameworks/XeniOS.framework/XeniOS"),
            Bundle.main.privateFrameworksURL?.appendingPathComponent("XeniOS.framework/XeniOS")
        ].compactMap { $0 }

        var loaded: UnsafeMutableRawPointer?
        for url in candidates {
            loaded = dlopen(url.path, RTLD_NOW | RTLD_LOCAL)
            if loaded != nil { break }
        }
        guard let loaded else {
            throw ConverterError.missingFramework
        }

        func symbol<T>(_ name: String, as type: T.Type) throws -> T {
            guard let pointer = dlsym(loaded, name) else {
                throw ConverterError.missingSymbol(name)
            }
            return unsafeBitCast(pointer, to: type)
        }

        do {
            handle = loaded
            estimateFunction = try symbol("xe_texel_zar_estimate_path", as: EstimateFunction.self)
            convertFunction = try symbol("xe_texel_zar_convert_path", as: ConvertFunction.self)
            validateFunction = try symbol("xe_texel_zar_validate_archive", as: ValidateFunction.self)
        } catch {
            dlclose(loaded)
            throw error
        }
    }

    deinit {
        // The converter has no emulator session or background worker of its own.
        // Callers must wait for estimate/convert to return before releasing it.
        dlclose(handle)
    }

    func estimate(sourceURL: URL, outputURL: URL) throws -> XeniOSZarEstimate {
        var inputBytes: UInt64 = 0
        var estimatedBytes: UInt64 = 0
        var errorBuffer = [CChar](repeating: 0, count: 512)

        let status = errorBuffer.withUnsafeMutableBufferPointer { buffer in
            sourceURL.path.withCString { source in
                outputURL.path.withCString { output in
                    estimateFunction(
                        source, output, &inputBytes, &estimatedBytes,
                        buffer.baseAddress, UInt64(buffer.count)
                    )
                }
            }
        }
        guard status == 0 else {
            throw ConverterError.operationFailed(Self.message(from: errorBuffer))
        }
        return XeniOSZarEstimate(
            inputBytes: inputBytes,
            estimatedOutputBytes: estimatedBytes
        )
    }

    func convert(
        sourceURL: URL,
        outputURL: URL,
        onProgress: @escaping @Sendable (XeniOSZarProgress) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws -> XeniOSZarConversionResult {
        guard outputURL.pathExtension.lowercased() == "zar" else {
            throw ConverterError.invalidOutput
        }

        let callbacks = CallbackContext(onProgress: onProgress, isCancelled: isCancelled)
        let opaqueContext = Unmanaged.passRetained(callbacks).toOpaque()
        defer { Unmanaged<CallbackContext>.fromOpaque(opaqueContext).release() }

        var filesWritten: UInt32 = 0
        var bytesWritten: UInt64 = 0
        var totalBytes: UInt64 = 0
        var storageFull: UInt8 = 0
        var errorBuffer = [CChar](repeating: 0, count: 512)

        let status = errorBuffer.withUnsafeMutableBufferPointer { buffer in
            sourceURL.path.withCString { source in
                outputURL.path.withCString { output in
                    convertFunction(
                        source, output,
                        Self.progressTrampoline,
                        Self.cancelTrampoline,
                        opaqueContext,
                        &filesWritten,
                        &bytesWritten,
                        &totalBytes,
                        &storageFull,
                        buffer.baseAddress,
                        UInt64(buffer.count)
                    )
                }
            }
        }

        if status == 9 {
            throw CancellationError()
        }
        guard status == 0 else {
            throw ConverterError.operationFailed(Self.message(from: errorBuffer))
        }

        return XeniOSZarConversionResult(
            filesWritten: filesWritten,
            bytesWritten: bytesWritten,
            totalBytes: totalBytes,
            storageFull: storageFull != 0
        )
    }

    func validate(archiveURL: URL) throws {
        var valid: UInt8 = 0
        var errorBuffer = [CChar](repeating: 0, count: 512)
        let status = errorBuffer.withUnsafeMutableBufferPointer { buffer in
            archiveURL.path.withCString { path in
                validateFunction(path, &valid, buffer.baseAddress, UInt64(buffer.count))
            }
        }
        guard status == 0, valid != 0 else {
            throw ConverterError.operationFailed(Self.message(from: errorBuffer))
        }
    }

    private static func message(from buffer: [CChar]) -> String {
        buffer.withUnsafeBufferPointer { pointer in
            guard let baseAddress = pointer.baseAddress, baseAddress.pointee != 0 else {
                return ""
            }
            return String(cString: baseAddress)
        }
    }
}
