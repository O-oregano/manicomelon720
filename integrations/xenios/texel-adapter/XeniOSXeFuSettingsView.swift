import Darwin
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Texel settings surface for the user-supplied original-Xbox compatibility files.
/// The actual validation, transactional copy, and storage layout are owned by XeniOS.
struct XeniOSXeFuSettingsView: View {
    @State private var installed = false
    @State private var ready = false
    @State private var importing = false
    @State private var installing = false
    @State private var progress = 0
    @State private var fileImporterPresented = false
    @State private var replaceConfirmationPresented = false
    @State private var removeConfirmationPresented = false
    @State private var pendingURLs: [URL] = []
    @State private var installHandle: UnsafeMutableRawPointer?
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section("Xbox original · XeFu") {
                HStack {
                    Label("Archivos de compatibilidad", systemImage: "externaldrive")
                    Spacer()
                    Text(ready ? "Listos" : (installed ? "Incompletos" : "No instalados"))
                        .foregroundStyle(ready ? .green : .secondary)
                }
                Text("Xbox original funciona mediante el emulador de compatibilidad de Xbox 360. XeniOS no incluye esos archivos.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("Selecciona la carpeta Compatibility del disco duro de una Xbox 360, la carpeta que la contiene o sus archivos. Debe incluir xbox.xex y los builds xefu*.xex.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button {
                    fileImporterPresented = true
                } label: {
                    Label(installed ? "Reemplazar archivos de compatibilidad" : "Importar archivos de compatibilidad", systemImage: "square.and.arrow.down")
                }
                .disabled(installing || importing)

                if installing {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: Double(progress), total: 100)
                        Text("Instalando XeFu… \(progress)%")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Cancelar instalación", role: .cancel) {
                            cancelInstall()
                        }
                    }
                }

                if installed {
                    Button("Eliminar archivos instalados", role: .destructive) {
                        removeConfirmationPresented = true
                    }
                    .disabled(installing)
                }
            }

            Section("Almacenamiento") {
                Text("XeniOS administra la carpeta XeFu dentro de su propio almacenamiento. Los archivos se copian; los originales que selecciones no se modifican.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Compatibilidad Xbox")
        .navigationBarTitleDisplayMode(.inline)
        .task { refreshStatus() }
        .fileImporter(
            isPresented: $fileImporterPresented,
            allowedContentTypes: [.folder, .item],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                guard !urls.isEmpty else { return }
                pendingURLs = urls
                if installed {
                    replaceConfirmationPresented = true
                } else {
                    beginInstall(urls)
                }
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
        .confirmationDialog(
            "¿Reemplazar los archivos XeFu actuales?",
            isPresented: $replaceConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("Reemplazar", role: .destructive) {
                beginInstall(pendingURLs)
            }
            Button("Cancelar", role: .cancel) { pendingURLs = [] }
        } message: {
            Text("XeniOS prepara la nueva instalación por separado y conserva la anterior si la copia falla.")
        }
        .confirmationDialog(
            "¿Eliminar los archivos de compatibilidad?",
            isPresented: $removeConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("Eliminar", role: .destructive) { removeInstallation() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Solo se eliminará la carpeta XeFu administrada por XeniOS. No se borrarán tus juegos ni tus archivos originales.")
        }
        .alert("Compatibilidad Xbox", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("Aceptar", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private typealias SetStorageRootFunction = @convention(c) (UnsafePointer<CChar>?) -> Int32
    private typealias StatusFunction = @convention(c) () -> UInt8
    private typealias RemoveFunction = @convention(c) () -> UInt8
    private typealias ProgressCallback = @convention(c) (Int32, UnsafeMutableRawPointer?) -> Void
    private typealias CompletionCallback = @convention(c) (Int32, UnsafeMutableRawPointer?) -> Void
    private typealias InstallFunction = @convention(c) (
        UnsafePointer<UnsafePointer<CChar>?>?, UInt32,
        ProgressCallback?, CompletionCallback?, UnsafeMutableRawPointer?
    ) -> UnsafeMutableRawPointer?
    private typealias CancelFunction = @convention(c) (UnsafeMutableRawPointer?) -> Void
    private typealias ReleaseFunction = @convention(c) (UnsafeMutableRawPointer?) -> Void

    private final class CallbackBox: @unchecked Sendable {
        let onProgress: @Sendable (Int32) -> Void
        let onCompletion: @Sendable (Int32) -> Void
        let scopedURLs: [URL]

        init(onProgress: @escaping @Sendable (Int32) -> Void,
             onCompletion: @escaping @Sendable (Int32) -> Void,
             scopedURLs: [URL]) {
            self.onProgress = onProgress
            self.onCompletion = onCompletion
            self.scopedURLs = scopedURLs
        }
    }

    private static let progressTrampoline: ProgressCallback = { percent, opaque in
        guard let opaque else { return }
        let box = Unmanaged<CallbackBox>.fromOpaque(opaque).takeUnretainedValue()
        box.onProgress(percent)
    }

    private static let completionTrampoline: CompletionCallback = { result, opaque in
        guard let opaque else { return }
        let box = Unmanaged<CallbackBox>.fromOpaque(opaque).takeRetainedValue()
        box.onCompletion(result)
    }

    private func frameworkSymbol<T>(_ name: String, as type: T.Type) -> T? {
        let paths = [
            Bundle.main.bundleURL.appendingPathComponent("Frameworks/XeniOS.framework/XeniOS"),
            Bundle.main.privateFrameworksURL?.appendingPathComponent("XeniOS.framework/XeniOS")
        ].compactMap { $0 }
        for path in paths {
            if let handle = dlopen(path.path, RTLD_NOW | RTLD_LOCAL),
               let pointer = dlsym(handle, name) {
                return unsafeBitCast(pointer, to: type)
            }
        }
        return nil
    }

    private func configureStorageRoot() -> Bool {
        guard let setRoot = frameworkSymbol("xe_texel_xefu_set_storage_root", as: SetStorageRootFunction.self),
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return false
        }
        // Keep Settings on the exact same root used by XeniOSPlayerView:
        // Application Support/XeniOS/Storage/xefu.
        let root = support
            .appendingPathComponent("XeniOS", isDirectory: true)
            .appendingPathComponent("Storage", isDirectory: true)
        let legacyRoot = support.appendingPathComponent("Storage", isDirectory: true)
        let legacyXeFu = legacyRoot.appendingPathComponent("xefu", isDirectory: true)
        let canonicalXeFu = root.appendingPathComponent("xefu", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            // Earlier builds installed through Settings into Application Support/Storage.
            // Move that existing installation into XeniOS' canonical root once, without
            // overwriting or deleting a newer canonical installation.
            if FileManager.default.fileExists(atPath: legacyXeFu.path),
               !FileManager.default.fileExists(atPath: canonicalXeFu.path) {
                try FileManager.default.moveItem(at: legacyXeFu, to: canonicalXeFu)
            }
        } catch {
            errorMessage = "No se pudo preparar o recuperar la instalación XeFu existente: \\(error.localizedDescription)"
            return false
        }
        return root.path.withCString { setRoot($0) == 0 }
    }

    private func refreshStatus() {
        guard configureStorageRoot(),
              let installedFunction = frameworkSymbol("xe_texel_xefu_is_installed", as: StatusFunction.self),
              let readyFunction = frameworkSymbol("xe_texel_xefu_is_ready", as: StatusFunction.self) else {
            errorMessage = "Esta compilación no incluye el administrador XeFu de XeniOS."
            return
        }
        installed = installedFunction() != 0
        ready = readyFunction() != 0
    }

    private func beginInstall(_ urls: [URL]) {
        guard configureStorageRoot() else {
            errorMessage = "No se pudo preparar el almacenamiento de XeniOS."
            return
        }
        guard !urls.isEmpty,
              let installFunction = frameworkSymbol("xe_texel_xefu_install_paths", as: InstallFunction.self) else {
            errorMessage = "No se encontró el instalador XeFu de XeniOS."
            return
        }

        installing = true
        progress = 0
        let scopedURLs = urls.filter { $0.startAccessingSecurityScopedResource() }
        let box = CallbackBox(
            onProgress: { value in
                Task { @MainActor in self.progress = max(0, min(100, Int(value))) }
            },
            onCompletion: { result in
                Task { @MainActor in
                    if let handle = self.installHandle,
                       let release = self.frameworkSymbol("xe_texel_xefu_release_install", as: ReleaseFunction.self) {
                        release(handle)
                    }
                    for url in scopedURLs {
                        url.stopAccessingSecurityScopedResource()
                    }
                    self.installing = false
                    self.installHandle = nil
                    switch result {
                    case 0:
                        self.errorMessage = nil
                    case 1:
                        self.errorMessage = "La instalación fue cancelada."
                    case 2:
                        self.errorMessage = "La selección no contiene XeFu válido. Elige la carpeta Compatibility con xbox.xex y los builds xefu*.xex."
                    default:
                        self.errorMessage = "XeniOS no pudo copiar los archivos. Comprueba el espacio disponible; la instalación anterior se conserva si la copia falla."
                    }
                    self.refreshStatus()
                }
            },
            scopedURLs: scopedURLs
        )
        let opaque = Unmanaged.passRetained(box).toOpaque()
        let cPaths = urls.map { strdup($0.path) }
        defer { cPaths.forEach { free($0) } }
        let pointers: [UnsafePointer<CChar>?] = cPaths.map { $0.map { UnsafePointer($0) } }
        let handle = pointers.withUnsafeBufferPointer { buffer in
            installFunction(
                buffer.baseAddress, UInt32(buffer.count),
                Self.progressTrampoline, Self.completionTrampoline, opaque
            )
        }
        guard let handle else {
            Unmanaged<CallbackBox>.fromOpaque(opaque).release()
            for url in scopedURLs {
                url.stopAccessingSecurityScopedResource()
            }
            installing = false
            errorMessage = "No se pudo iniciar el instalador XeFu."
            return
        }
        installHandle = handle
    }

    private func cancelInstall() {
        guard let installHandle,
              let cancelFunction = frameworkSymbol("xe_texel_xefu_cancel_install", as: CancelFunction.self) else { return }
        cancelFunction(installHandle)
    }

    private func removeInstallation() {
        guard configureStorageRoot() else {
            errorMessage = "No se pudo preparar el almacenamiento de XeniOS."
            return
        }
        guard let removeFunction = frameworkSymbol("xe_texel_xefu_remove", as: RemoveFunction.self) else {
            errorMessage = "No se encontró la función para administrar XeFu."
            return
        }
        guard removeFunction() != 0 else {
            errorMessage = "XeniOS no pudo eliminar la carpeta XeFu."
            return
        }
        refreshStatus()
    }
}
