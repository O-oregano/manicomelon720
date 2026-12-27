import Darwin
import Foundation
import SwiftUI
import UIKit

private struct XeFuNativeInfo {
    var installed: UInt8 = 0
    var hasAutomatic: UInt8 = 0
    var reserved: UInt16 = 0
    var launcherCount: UInt32 = 0
    var size: UInt64 = 0
}

struct XeniOSXeFuInfo: Sendable {
    let installed: Bool
    let hasAutomatic: Bool
    let launcherCount: Int
    let size: UInt64
}

private final class XeFuCallbackBox: @unchecked Sendable {
    let onProgress: @MainActor (Int) -> Void
    let onCompletion: @MainActor (Int) -> Void

    init(
        onProgress: @escaping @MainActor (Int) -> Void,
        onCompletion: @escaping @MainActor (Int) -> Void
    ) {
        self.onProgress = onProgress
        self.onCompletion = onCompletion
    }
}

private typealias XeFuProgressCallback = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Void
private typealias XeFuCompletionCallback = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Void

private let xeFuProgressCallback: XeFuProgressCallback = { context, percent in
    guard let context else { return }
    let box = Unmanaged<XeFuCallbackBox>.fromOpaque(context).takeUnretainedValue()
    Task { @MainActor in
        box.onProgress(Int(percent))
    }
}

private let xeFuCompletionCallback: XeFuCompletionCallback = { context, result in
    guard let context else { return }
    let box = Unmanaged<XeFuCallbackBox>.fromOpaque(context).takeRetainedValue()
    Task { @MainActor in
        box.onCompletion(Int(result))
    }
}

private final class XeniOSXeFuBridge: @unchecked Sendable {
    private typealias SetStorageRoot = @convention(c) (UnsafePointer<CChar>?) -> Int32
    private typealias ReadInfo = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    private typealias PresentPicker = @convention(c) (
        UnsafeMutableRawPointer?,
        XeFuProgressCallback?,
        XeFuCompletionCallback?,
        UnsafeMutableRawPointer?
    ) -> Int32
    private typealias CancelInstall = @convention(c) () -> Void

    static let shared: XeniOSXeFuBridge? = try? XeniOSXeFuBridge()

    private let handle: UnsafeMutableRawPointer
    private let setStorageRootFunction: SetStorageRoot
    private let readInfoFunction: ReadInfo
    private let presentPickerFunction: PresentPicker
    private let cancelInstallFunction: CancelInstall

    private init() throws {
        let binary = Bundle.main.bundleURL
            .appendingPathComponent("Frameworks/XeniOS.framework/XeniOS")
        guard let loaded = dlopen(binary.path, RTLD_NOW | RTLD_LOCAL) else {
            throw BridgeError.missingFramework
        }
        handle = loaded

        func symbol<T>(_ name: String, as type: T.Type) throws -> T {
            guard let pointer = dlsym(loaded, name) else {
                throw BridgeError.missingSymbol(name)
            }
            return unsafeBitCast(pointer, to: type)
        }

        setStorageRootFunction = try symbol("xe_texel_xefu_set_storage_root", as: SetStorageRoot.self)
        readInfoFunction = try symbol("xe_texel_xefu_read_info", as: ReadInfo.self)
        presentPickerFunction = try symbol("xe_texel_xefu_present_picker", as: PresentPicker.self)
        cancelInstallFunction = try symbol("xe_texel_xefu_cancel_install", as: CancelInstall.self)
    }

    enum BridgeError: LocalizedError {
        case missingFramework
        case missingSymbol(String)
        case operationFailed(Int32)

        var errorDescription: String? {
            switch self {
            case .missingFramework:
                return "No se encontró el framework XeniOS."
            case .missingSymbol(let name):
                return "XeniOS no contiene la función necesaria: \(name)."
            case .operationFailed(let code):
                return "La operación de XeniOS falló (\(code))."
            }
        }
    }

    func setStorageRoot(_ path: String) throws {
        let result = path.withCString { setStorageRootFunction($0) }
        guard result == 0 else { throw BridgeError.operationFailed(result) }
    }

    func readInfo() throws -> XeniOSXeFuInfo {
        var native = XeFuNativeInfo()
        let result = withUnsafeMutablePointer(to: &native) { pointer in
            readInfoFunction(UnsafeMutableRawPointer(pointer))
        }
        guard result == 0 else { throw BridgeError.operationFailed(result) }
        return XeniOSXeFuInfo(
            installed: native.installed != 0,
            hasAutomatic: native.hasAutomatic != 0,
            launcherCount: Int(native.launcherCount),
            size: native.size
        )
    }

    @MainActor
    func presentPicker(
        from presenter: UIViewController,
        onProgress: @escaping @MainActor (Int) -> Void,
        onCompletion: @escaping @MainActor (Int) -> Void
    ) throws {
        let box = XeFuCallbackBox(onProgress: onProgress, onCompletion: onCompletion)
        let context = Unmanaged.passRetained(box).toOpaque()
        let result = presentPickerFunction(
            Unmanaged.passUnretained(presenter).toOpaque(),
            xeFuProgressCallback,
            xeFuCompletionCallback,
            context
        )
        guard result == 0 else {
            Unmanaged<XeFuCallbackBox>.fromOpaque(context).release()
            throw BridgeError.operationFailed(result)
        }
    }

    func cancelInstall() {
        cancelInstallFunction()
    }
}

struct XeniOSXeFuSettingsView: View {
    @State private var info: XeniOSXeFuInfo?
    @State private var presenter: UIViewController?
    @State private var isSelectingFiles = false
    @State private var isInstalling = false
    @State private var progress = 0
    @State private var message: String?
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section("Xbox original") {
                Text("XeniOS ejecuta los juegos de Xbox original mediante el emulador de Xbox que incorporaba Xbox 360. Para activarlo necesitas aportar los archivos de compatibilidad de tu propia consola.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                LabeledContent("Archivos de compatibilidad") {
                    if let info {
                        if info.installed {
                            Text("Instalados").foregroundStyle(.green)
                        } else {
                            Text("No instalados").foregroundStyle(.secondary)
                        }
                    } else {
                        ProgressView()
                    }
                }

                if let info, info.installed {
                    LabeledContent("Tamaño", value: ByteCountFormatter.string(fromByteCount: Int64(clamping: info.size), countStyle: .file))
                    LabeledContent("Lanzadores detectados", value: launcherSummary(info))
                }

                Button {
                    beginInstallation()
                } label: {
                    Label("Instalar archivos Compatibility", systemImage: "folder.badge.plus")
                }
                .disabled(isSelectingFiles || isInstalling || presenter == nil || XeniOSXeFuBridge.shared == nil)

                if isSelectingFiles {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Esperando la selección de archivos…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if isInstalling {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: Double(progress), total: 100)
                        HStack {
                            Text("Copiando archivos… \(progress)%")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Cancelar", role: .destructive) {
                                bridgeCancelInstall()
                            }
                            .font(.caption)
                        }
                    }
                }

                if let message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section("Diagnóstico de XeniOS") {
                Text("El registro se conserva entre sesiones. Si un juego cierra Texel, vuelve a esta pantalla al abrir la app para compartir el último registro.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if FileManager.default.fileExists(atPath: XeniOSVideoDiagnostics.fileURL.path) {
                    ShareLink(item: XeniOSVideoDiagnostics.fileURL) {
                        Label("Compartir registro de diagnóstico", systemImage: "square.and.arrow.up")
                    }
                } else {
                    Text("Todavía no hay un registro disponible.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Text("Selecciona la carpeta Compatibility, la carpeta que la contiene o sus archivos. XeniOS validará la selección y copiará los componentes a su carpeta interna. Estos archivos no se incluyen en la aplicación.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Xbox original")
        .navigationBarTitleDisplayMode(.inline)
        .background {
            XeniOSViewControllerReader { presenter = $0 }
                .frame(width: 0, height: 0)
        }
        .task {
            await refreshInfo()
        }
    }

    private func launcherSummary(_ info: XeniOSXeFuInfo) -> String {
        if info.hasAutomatic && info.launcherCount > 0 {
            return "Automático y \(info.launcherCount) variantes"
        }
        return info.hasAutomatic ? "Automático" : "\(info.launcherCount)"
    }

    private func storageRootURL() throws -> URL {
        try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        .appendingPathComponent("XeniOS", isDirectory: true)
        .appendingPathComponent("Storage", isDirectory: true)
    }

    @MainActor
    private func refreshInfo() async {
        guard let bridge = XeniOSXeFuBridge.shared else {
            errorMessage = "No se pudo cargar XeniOS."
            return
        }
        do {
            let root = try storageRootURL()
            try bridge.setStorageRoot(root.path)
            let snapshot = try await Task.detached(priority: .utility) {
                try bridge.readInfo()
            }.value
            info = snapshot
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func beginInstallation() {
        guard let bridge = XeniOSXeFuBridge.shared, let presenter else { return }
        message = nil
        errorMessage = nil
        progress = 0
        isSelectingFiles = true
        isInstalling = false
        do {
            let root = try storageRootURL()
            try bridge.setStorageRoot(root.path)
            try bridge.presentPicker(
                from: presenter,
                onProgress: { value in
                    isSelectingFiles = false
                    isInstalling = true
                    progress = min(100, max(0, value))
                },
                onCompletion: { result in
                    isSelectingFiles = false
                    isInstalling = false
                    switch result {
                    case 0:
                        message = "Los archivos de compatibilidad se instalaron correctamente."
                    case 1:
                        break
                    case 2:
                        errorMessage = "La selección no contiene archivos XeFu válidos. Elige la carpeta Compatibility del disco de tu Xbox 360."
                    case 3:
                        errorMessage = "No se pudieron copiar los archivos. Comprueba el espacio disponible e inténtalo de nuevo."
                    case 4:
                        errorMessage = "Ya hay otra instalación de archivos de compatibilidad en curso. Espera a que termine."
                    default:
                        errorMessage = "XeniOS terminó la instalación con un resultado desconocido (\(result))."
                    }
                    Task { await refreshInfo() }
                }
            )
        } catch {
            isSelectingFiles = false
            isInstalling = false
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func bridgeCancelInstall() {
        XeniOSXeFuBridge.shared?.cancelInstall()
    }
}

@MainActor
private struct XeniOSViewControllerReader: UIViewControllerRepresentable {
    let onResolve: (UIViewController) -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        DispatchQueue.main.async {
            onResolve(controller)
        }
        return controller
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}
