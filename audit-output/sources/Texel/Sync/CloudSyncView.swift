import SwiftUI
import UniformTypeIdentifiers

struct CloudSyncView: View {
    @Environment(CloudSync.self) private var sync
    @Environment(ProStore.self) private var pro
    @State private var showPaywall = false
    @State private var deviceName = ""
    @State private var pickFolder = false
    @State private var confirmDisconnect = false
    @State private var folderError: String?
    @State private var folderService: SyncService?

    private var usesICloud: Bool { sync.connection?.service == .iCloud }

    /// iCloud Sync is one switch. Without Pro, turning it on opens the paywall.
    private var iCloudSwitch: Binding<Bool> {
        Binding(get: { usesICloud }, set: { on in
            if !on { sync.disconnect() } else if pro.isPro { sync.enableICloud() } else { showPaywall = true }
        })
    }

    private var iCloudSection: some View {
        Section {
            Toggle(isOn: iCloudSwitch) {
                HStack {
                    Label("iCloud Sync", systemImage: "icloud.fill")
                    if !pro.isPro { Spacer(); ProBadge() }
                }
            }
            .accessibilityIdentifier("cloudSync.iCloud")
            .disabled(sync.isWorking || (sync.connection != nil && !usesICloud))
        } footer: {
            if let other = sync.connection, other.service != .iCloud {
                Text(String(format: "Disconnect %@ to use iCloud Sync instead.".localized, other.service.title))
            } else if usesICloud && !pro.isPro {
                Text("iCloud Sync is paused. It is part of Texel Pro.")
            } else {
                Text("Your games, battery saves and save states stay together on iPhone, iPad and Mac with the same Apple Account. Nothing to set up. Uses your iCloud storage.")
            }
        }
    }

    private var deviceSection: some View {
        Section {
            LabeledContent {
                TextField("Device name", text: $deviceName, prompt: Text(verbatim: CloudSync.defaultDeviceName))
                    .multilineTextAlignment(.trailing)
                    .submitLabel(.done)
                    .onSubmit { sync.setDeviceName(deviceName) }
                    .accessibilityIdentifier("cloudSync.deviceName")
            } label: {
                // The label keeps its whole width ("Nombre del dispositivo" was cut off); the field takes the rest.
                Text("Device name").fixedSize()
            }
        } footer: {
            Text("Shown on your other devices, beside the saves made on this one.")
        }
    }

    /// Why saves may not have shown up yet, after the last pass.
    private func notes(for connection: SyncConnection) -> [String] {
        guard let report = sync.report else { return [] }
        var notes: [String] = []
        if report.otherDevices == 0 {
            switch connection.service {
            case .folder: notes.append("No other device has synced with this folder yet. On your other devices, choose this same folder in Cloud Sync.")
            case .iCloud: notes.append("No other device has synced with iCloud Sync yet. Turn on iCloud Sync on your other devices, signed in to the same Apple Account.")
            case .google, .dropbox: notes.append("No other device has synced with this account yet. Connect the same account on your other devices.")
            }
        }
        if report.waiting > 0 {
            notes.append("Some saves or games from your other devices haven’t finished arriving. Texel checks again in a minute.")
        }
        if sync.uploadState == .pending {
            notes.append("iCloud Drive is still uploading this device’s latest saves. Your other devices get them when it finishes.")
        }
        if report.removedGames > 0 {
            notes.append("Games you removed from this device keep their saves in the cloud. Restore them below to play them here again.")
        }
        return notes
    }

    /// Where games go: "iCloud" for iCloud Sync, the service otherwise.
    private func cloudName(_ connection: SyncConnection) -> String {
        connection.service == .iCloud ? "iCloud" : connection.service.title
    }

    /// Whether games sync at all. Off, games stay on each device and only saves travel, for players with little
    /// cloud storage. The Texel folder choice below follows it.
    private func gamesSection(_ connection: SyncConnection) -> some View {
        Section {
            Toggle("Sync games", isOn: Binding(get: { sync.syncGames }, set: { sync.setSyncGames($0) }))
                .accessibilityIdentifier("cloudSync.syncGames")
        } footer: {
            if sync.syncGames {
                Text(String(format: "Your games go to %@ with their saves, and games from your other devices download here.".localized,
                            cloudName(connection)))
            } else {
                Text(String(format: "Games stay on each device. Only saves and save states go to %@. Games already there stay.".localized,
                            cloudName(connection)))
            }
        }
    }

    /// Google Drive: where the player finds their games and saves, what the Texel folder copies, and how far the copy
    /// has got.
    private var driveFolderSection: some View {
        let contents = sync.driveFolderContents
        let copying = contents != .off
        // The last pass's report, when it went with this choice (it is redone as soon as the choice changes).
        let folder = copying ? sync.driveFolder : nil
        return Section {
            LabeledContent("Saved in") { Text(verbatim: copying ? "Google Drive › Texel" : "Google Drive") }
                .accessibilityIdentifier("cloudSync.driveFolder")
            Picker("Copy to the Texel folder", selection: Binding(get: { sync.driveFolderContents }, set: { sync.setDriveFolderContents($0) })) {
                // Without games syncing, there are no games of this device's to copy.
                ForEach(DriveFolderContents.allCases.filter { sync.syncGames || $0.copiesGames == false }) { Text($0.title.localized).tag($0) }
            }
            .accessibilityIdentifier("cloudSync.driveFolderContents")
            if let folder {
                if folder.total > 0, !folder.needsAccess {
                    LabeledContent {
                        Text(String(format: "%lld of %lld files".localized, folder.copied, folder.total))
                    } label: {
                        Text("Copied to the Texel folder")
                        Text((folder.contents ?? .savesAndGames).title.localized)
                    }
                    .accessibilityIdentifier("cloudSync.driveFolderProgress")
                }
                if folder.needsAccess {
                    Button("Allow the Texel folder") { Task { await sync.allowDriveFolder() } }
                        .disabled(sync.signingIn || sync.isWorking)
                }
            }
            if !(folder?.needsAccess ?? false), let id = sync.driveFolder?.folderID, let url = URL(string: "https://drive.google.com/drive/folders/" + id) {
                Link("Open in Google Drive", destination: url)
            }
        } header: {
            Text("Where your saves are")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if folder?.needsAccess == true {
                    Text(DriveFolderNeedsAccess().errorDescription ?? "")
                } else {
                    switch contents {
                    case .savesAndGames:
                        Text("Your games and saves are in a Texel folder in My Drive, with readable names. Texel also keeps Drive’s hidden app data up to date, for your devices that still have an earlier version of Texel.")
                    case .savesOnly where !sync.syncGames:
                        Text("Your saves are in a Texel folder in My Drive, with readable names.")
                    case .savesOnly:
                        Text("Your saves are in a Texel folder in My Drive, with readable names. Games stay in Drive’s hidden app data, where everything keeps syncing.")
                    case .off where !sync.syncGames:
                        Text("Nothing is copied to the Texel folder, and files already there stay. Your saves keep syncing in Drive’s hidden app data.")
                    case .off:
                        Text("Nothing is copied to the Texel folder, and files already there stay. Your games and saves keep syncing in Drive’s hidden app data.")
                    }
                }
                if sync.syncGames {
                    Text("Saves take little space. Copying games too stores each game twice in your Google Drive.")
                }
                if let folder {
                    if folder.gameFilesLeft > 0 {
                        Text("Games copied earlier are still in the Texel folder. Delete them in Google Drive if you need the space.")
                    }
                    if folder.noRoom > 0, !folder.needsAccess {
                        Text("Some files weren’t copied into the Texel folder because your Google Drive is almost full. Your saves keep syncing.")
                    }
                    if let problem = folder.problem {
                        Text(String(format: "Copying to the Texel folder stopped: %@".localized, problem))
                    }
                }
            }
        }
    }

    var body: some View {
        Form {
            iCloudSection
            if let connection = sync.connection {
                Section {
                    if !usesICloud {
                        LabeledContent("Service", value: connection.service.title)
                        if let folder = connection.folderName { LabeledContent("Folder", value: folder) }
                        Toggle("Sync automatically", isOn: Binding(get: { sync.automatic }, set: { sync.setAutomatic($0) }))
                    }
                    if let date = sync.lastSync { LabeledContent("Last sync") { Text(date, format: .dateTime.month().day().hour().minute()) } }
                    if let date = sync.lastReceived {
                        LabeledContent("Last save received") { Text(date, format: .dateTime.month().day().hour().minute()) }
                    }
                    if let date = sync.lastSent {
                        LabeledContent("Last save sent") { Text(date, format: .dateTime.month().day().hour().minute()) }
                    }
                    if sync.isWorking {
                        HStack { ProgressView(); Text(sync.status.localized) }
                        Button("Stop sync") { sync.stop() }
                    } else {
                        Button("Sync now") { sync.syncNow() }
                    }
                } footer: {
                    Text("Automatic sync runs when you open Texel, import a game, or finish playing.")
                    + Text(verbatim: " ") + Text("A Switch save arrives on a device after the game has been started there once.")
                }
                gamesSection(connection)
                if connection.service == .google { driveFolderSection }
                if !notes(for: connection).isEmpty {
                    Section {
                        ForEach(notes(for: connection), id: \.self) { note in
                            Text(note.localized).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("cloudSync.notes")
                }
                if !sync.conflicts.isEmpty {
                    Section("Choose a save version") {
                        ForEach(sync.conflicts) { conflict in
                            NavigationLink {
                                SaveConflictView(conflict: conflict)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(conflict.title.localized)
                                    Text(SyncSlot.title(conflict.slot)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section {
                    // Restoring brings a game back from the cloud, which needs games to sync.
                    if sync.syncGames {
                        Button("Restore games removed from this device") { sync.syncNow(restoreRemoved: true) }
                    }
                    if !usesICloud { Button("Disconnect", role: .destructive) { confirmDisconnect = true } }
                } footer: {
                    Text("Removing a game from your library keeps its cloud copy. Disconnecting keeps your games and saves on this device and in the cloud.")
                }
                .disabled(sync.isWorking)
            } else {
                Section {
                    Button { pickFolder = true } label: { Label("Choose iCloud Drive folder", systemImage: "icloud") }
                } footer: {
                    Text("Choose the same folder on each device. Texel creates a Texel Sync folder inside it. Other Files locations that allow folder access work here too.")
                }
                Section {
                    ForEach([SyncService.google, .dropbox], id: \.self) { service in
                        if service.configured {
                            Button { Task { await sync.connectAccount(service) } } label: {
                                Label(String(format: "Connect %@".localized, service.title), systemImage: "person.crop.circle")
                            }
                        } else {
                            Button { folderService = service } label: {
                                Label(String(format: "Use %@ in Files".localized, service.title), systemImage: "folder")
                            }
                        }
                    }
                    if sync.signingIn { ProgressView("Signing in") }
                } footer: {
                    Text("Connect the same account on each device to sync ROMs, battery saves, and save states with their screenshots.")
                }
                .disabled(sync.signingIn)
            }
            deviceSection
            if let error = sync.problem ?? folderError {
                Section("Sync needs attention") { Text(error.localized).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Cloud Sync")
        .onAppear { deviceName = sync.deviceName ?? "" }
        .onDisappear { sync.setDeviceName(deviceName) }
        .sheet(isPresented: $showPaywall) { PaywallView(highlight: .iCloudSync) }
        .texelFileImporter(isPresented: $pickFolder, allowedContentTypes: [.folder]) { result in
            do { let url = try result.get(); folderError = nil; sync.chooseFolder(url) }
            catch let error as CocoaError where error.code == .userCancelled {}
            catch { folderError = error.localizedDescription }
        }
        .confirmationDialog("Disconnect this device from cloud sync?", isPresented: $confirmDisconnect) {
            Button("Disconnect", role: .destructive) { sync.disconnect() }
        }
        .alert(String(format: "Use %@ in Files".localized, folderService?.title ?? "a provider".localized),
               isPresented: Binding(get: { folderService != nil }, set: { if !$0 { folderService = nil } })) {
            Button("Choose folder") { pickFolder = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Sign in to the provider’s iOS app and enable its location in Files. Choose the same folder on each device if the provider allows folder selection. Direct account sign-in requires a configured Texel build.")
        }
    }
}

private struct SaveConflictView: View {
    let conflict: SyncConflict
    @Environment(CloudSync.self) private var sync
    @Environment(\.dismiss) private var dismiss
    @State private var selected: SaveRevision?

    var body: some View {
        List {
            Section {
                ForEach(conflict.versions) { version in
                    Button { selected = version } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(version.deviceName + (version.writer == sync.connection?.id ? " " + "(this device)".localized : ""))
                            Text(version.date.formatted(date: .abbreviated, time: .standard))
                            Text(version.files.isEmpty ? "Deleted".localized : ByteCountFormatter.string(fromByteCount: version.files.values.reduce(0) { $0 + $1.size }, countStyle: .file))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: { Text(conflict.title.localized) } footer: {
                Text("These versions were changed independently. Choose the one you want to use across your devices.")
            }
        }
        .disabled(sync.isWorking)
        .navigationTitle(SyncSlot.title(conflict.slot))
        .confirmationDialog("Use this version across your devices?", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }), presenting: selected) { version in
            Button(version.files.isEmpty ? "Use deletion" : "Use this save", role: .destructive) {
                sync.syncNow(choice: SyncChoice(conflict: conflict, versionID: version.id))
                dismiss()
            }
        }
    }
}
