import SwiftUI

struct OpenSourceComponent: Identifiable, Hashable {
    let id: String
    let name: String
    let role: String
    let license: String
    let sourceURL: URL
    let frameworkName: String?
    let licenseFiles: [String]
    let bundleSubdirectory: String?
    /// Shown instead of a license file, for code ported into Texel's own sources.
    let notice: String?

    init(
        id: String,
        name: String,
        role: String,
        license: String,
        sourceURL: String,
        frameworkName: String? = nil,
        licenseFiles: [String] = ["LICENSE"],
        bundleSubdirectory: String? = nil,
        notice: String? = nil
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.license = license
        self.sourceURL = URL(string: sourceURL)!
        self.frameworkName = frameworkName
        self.licenseFiles = licenseFiles
        self.bundleSubdirectory = bundleSubdirectory
        self.notice = notice
    }

    /// False for a core this build leaves out (Release builds drop Play!, which only runs without a PS2 BIOS).
    var isShipped: Bool {
        guard let frameworkName, let frameworks = Bundle.main.privateFrameworksPath else { return true }
        return FileManager.default.fileExists(atPath: frameworks + "/\(frameworkName).framework")
    }

    func bundledLicenseText(in bundle: Bundle = .main) -> String {
        var sections: [String] = []
        if let frameworkName, let frameworksURL = bundle.privateFrameworksURL {
            let frameworkURL = frameworksURL.appendingPathComponent(frameworkName + ".framework", isDirectory: true)
            for file in licenseFiles {
                let url = frameworkURL.appendingPathComponent(file)
                if let text = try? String(contentsOf: url, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    sections.append(licenseFiles.count > 1 ? "=== \(file) ===\n\n\(text)" : text)
                }
            }
        } else if let bundleSubdirectory, let root = bundle.resourceURL?.appendingPathComponent(bundleSubdirectory, isDirectory: true) {
            let urls = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil))?.sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
            for url in urls {
                if let text = try? String(contentsOf: url, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    sections.append("=== \(url.lastPathComponent) ===\n\n\(text)")
                }
            }
        }
        if !sections.isEmpty { return sections.joined(separator: "\n\n") }
        if let notice { return "\(name)\nLicense: \(license)\nSource: \(sourceURL.absoluteString)\n\n\(notice)" }
        return "\(name)\nLicense: \(license)\nSource: \(sourceURL.absoluteString)"
    }

    static let texel = OpenSourceComponent(
        id: "texel",
        name: "Texel",
        role: "iOS frontend and emulation host",
        license: "GPL-3.0",
        sourceURL: "https://git.intrapixel.com/texel/Texel",
        licenseFiles: []
    )

    static let cores: [OpenSourceComponent] = [
        .init(id: "armsx2", name: "ARMSX2 (PCSX2 fork)", role: "PlayStation 2 core (with BIOS)", license: "GPL-3.0",
              sourceURL: "https://github.com/ARMSX2/ARMSX2", frameworkName: "armsx2_libretro"),
        .init(id: "play", name: "Play!", role: "PlayStation 2 core (without BIOS)", license: "BSD-2-Clause",
              sourceURL: "https://github.com/jpd002/Play-", frameworkName: "TexelPS2Play"),
        .init(id: "switch", name: "MeloNX / Ryujinx", role: "Nintendo Switch system services and graphics", license: "GPL-3.0 (MeloNX), MIT (Ryujinx)",
              sourceURL: "https://starforgejo.dev/projects/MeloNX", frameworkName: "TexelSwitch",
              licenseFiles: ["LICENSE-MeloNX", "ThirdParty-MeloNX.txt", "ThirdParty-Switch-Dependencies.txt", "LICENSE-DotNet", "ThirdParty-DotNet.txt"]),
        .init(id: "switch-cpu", name: "Unicorn", role: "Nintendo Switch CPU interpreter", license: "GPL-2.0",
              sourceURL: "https://github.com/justjake/unicorn", frameworkName: "TexelSwitch",
              licenseFiles: ["AUTHORS-Unicorn.txt", "LICENSE-Unicorn", "LICENSE-Unicorn-LGPL", "ThirdParty-Switch-CPU.txt"]),
        .init(id: "cemu", name: "Cemu (MuffinEMU)", role: "Wii U core", license: "MPL-2.0",
              sourceURL: "https://github.com/MuffinEMU/Muffin-EMU", frameworkName: "TexelWiiU"),
        .init(id: "dolphin", name: "Dolphin", role: "GameCube & Wii core", license: "GPL-2.0-or-later",
              sourceURL: "https://github.com/dolphin-emu/dolphin", frameworkName: "TexelWii"),
        .init(id: "azahar", name: "Azahar", role: "Nintendo 3DS core, with keyboard, microphone and interpreter changes from Daiuno's Azahar fork (github.com/Daiuno/azahar)", license: "GPL-3.0",
              sourceURL: "https://github.com/azahar-emu/azahar", frameworkName: "Texel3DS"),
        .init(id: "ppsspp", name: "PPSSPP", role: "PlayStation Portable core", license: "GPL-2.0-or-later",
              sourceURL: "https://github.com/hrydgard/ppsspp", frameworkName: "TexelPSP",
              licenseFiles: ["LICENSE", "LICENSE.FFmpeg"]),
        .init(id: "flycast", name: "Flycast", role: "Dreamcast core", license: "GPL-2.0-or-later",
              sourceURL: "https://github.com/flyinghead/flycast", frameworkName: "TexelDreamcast",
              licenseFiles: ["LICENSE", "ThirdParty.txt"]),
        .init(id: "melonds", name: "melonDS", role: "Nintendo DS core", license: "GPL-3.0",
              sourceURL: "https://github.com/melonDS-emu/melonDS", frameworkName: "TexelDS"),
        .init(id: "mupen64plus", name: "mupen64plus-next", role: "Nintendo 64 core", license: "GPL-2.0-or-later",
              sourceURL: "https://github.com/libretro/mupen64plus-libretro-nx", frameworkName: "TexelN64"),
        .init(id: "pcsx_rearmed", name: "PCSX-ReARMed", role: "PlayStation core", license: "GPL-2.0-or-later",
              sourceURL: "https://github.com/libretro/pcsx_rearmed", frameworkName: "TexelPS1"),
        .init(id: "beetle_saturn", name: "Beetle Saturn (Mednafen)", role: "Sega Saturn core", license: "GPL-2.0-or-later",
              sourceURL: "https://github.com/libretro/beetle-saturn-libretro", frameworkName: "TexelSaturn",
              licenseFiles: ["LICENSE", "LICENSE.Tremor"]),
        .init(id: "mesen", name: "Mesen", role: "NES core", license: "GPL-3.0",
              sourceURL: "https://github.com/SourMesen/Mesen2", frameworkName: "TexelNES"),
        .init(id: "mesens", name: "Mesen-S", role: "Super NES core", license: "GPL-3.0",
              sourceURL: "https://github.com/SourMesen/Mesen-S", frameworkName: "TexelSNES"),
        .init(id: "clownmdemu", name: "ClownMDEmu", role: "Sega Genesis core", license: "AGPL-3.0",
              sourceURL: "https://github.com/Clownacy/clownmdemu-libretro", frameworkName: "TexelGenesis"),
        .init(id: "mgba", name: "mGBA", role: "Game Boy, Game Boy Color & GBA core", license: "MPL-2.0",
              sourceURL: "https://github.com/mgba-emu/mgba", frameworkName: "TexelGBA"),
        .init(id: "vita", name: "Texel Vita Core", role: "PlayStation Vita core", license: "GPL-2.0 / Apache-2.0 / MIT",
              sourceURL: "https://git.intrapixel.com/texel/Texel", frameworkName: "TexelVita",
              licenseFiles: ["LICENSE-Vion", "LICENSE-SPIRV-Cross", "LICENSE-glslang", "LICENSE-Boost", "LICENSE-fmt", "LICENSE-spdlog", "LICENSE-printf"]),
    ]

    static let libraries: [OpenSourceComponent] = [
        .init(id: "moltenvk", name: "MoltenVK", role: "Vulkan-to-Metal graphics translation", license: "Apache-2.0",
              sourceURL: "https://github.com/KhronosGroup/MoltenVK", frameworkName: "MoltenVK"),
        .init(id: "ffmpeg", name: "FFmpeg (ffmpeg-kit)", role: "Nintendo Switch game video decoding", license: "LGPL-3.0-or-later",
              sourceURL: "https://github.com/arthenica/ffmpeg-kit", frameworkName: "libavcodec",
              licenseFiles: ["LICENSE", "LICENSE.LAME", "LICENSE.LIBILBC", "LICENSE.LIBOGG", "LICENSE.LIBSNDFILE",
                             "LICENSE.LIBVORBIS", "LICENSE.OPENCORE-AMR", "LICENSE.OPUS", "LICENSE.SHINE", "LICENSE.SOXR",
                             "LICENSE.SPEEX", "LICENSE.TWOLAME", "LICENSE.VO-AMRWBENC"]),
        .init(id: "libarchive", name: "libarchive (TexelArchive)", role: "7z, RAR and archive extraction", license: "BSD-2-Clause",
              sourceURL: "https://github.com/libarchive/libarchive", bundleSubdirectory: "Licenses"),
        .init(id: "zfast-shaders", name: "zfast_lcd and zfast_crt", role: "LCD grid and Scanlines screen effects",
              license: "GPL-2.0-or-later", sourceURL: "https://github.com/libretro/slang-shaders", licenseFiles: [],
              notice: """
              Copyright (C) 2017 Greg Hogan (SoltanGris42)

              This program is free software; you can redistribute it and/or modify it under the terms of the GNU \
              General Public License as published by the Free Software Foundation; either version 2 of the License, \
              or (at your option) any later version.

              Ported to Metal for Texel (Texel/Emulation/ScreenEffects.metal) and used under version 3 of the GPL.
              """),
        .init(id: "crt-lottes", name: "crt-lottes", role: "CRT screen effect", license: "Public domain",
              sourceURL: "https://github.com/libretro/slang-shaders", licenseFiles: [],
              notice: """
              PUBLIC DOMAIN CRT STYLED SCAN-LINE SHADER, by Timothy Lottes. Adapted for RetroArch by the libretro \
              team; ported to Metal for Texel (Texel/Emulation/ScreenEffects.metal).
              """),
        // The RetroArch shaders for DS and Game Boy games (1.0.10). Each is credited again beside its Metal port.
        .init(id: "handheld-color", name: "nds-color, gba-color and gbc-color", role: "Original colours screen effect",
              license: "Public domain", sourceURL: "https://github.com/libretro/slang-shaders", licenseFiles: [],
              notice: """
              Shader Modified: Pokefan531
              Color Mangler
              Author: hunterk
              Optimized by: crashGG
              License: Public domain

              From handheld/shaders/color/nds-color.slang, gba-color.slang and gbc-color.slang in libretro's \
              slang-shaders; ported to Metal for Texel (Texel/Emulation/ScreenEffects.metal).
              """),
        .init(id: "lcd1x-nds", name: "lcd1x_nds", role: "DS LCD screen effect", license: "GPL-2.0-or-later",
              sourceURL: "https://github.com/libretro/slang-shaders", licenseFiles: [],
              notice: """
              lcd1x_nds shader. A slightly tweaked version of lcd3x:
              - Original lcd3x code written by Gigaherz and released into the public domain
              - Original 'nds_color' code written by hunterk, modified by Pokefan531 and released into the public domain
              Edited by jdgleaver

              This program is free software; you can redistribute it and/or modify it under the terms of the GNU \
              General Public License as published by the Free Software Foundation; either version 2 of the License, \
              or (at your option) any later version.

              From handheld/shaders/lcd1x_nds.slang in libretro's slang-shaders; ported to Metal for Texel \
              (Texel/Emulation/ScreenEffects.metal) and used under version 3 of the GPL.
              """),
        .init(id: "lcd3x", name: "lcd3x", role: "LCD subpixels screen effect", license: "Public domain",
              sourceURL: "https://github.com/libretro/slang-shaders", licenseFiles: [],
              notice: """
              Author: Gigaherz
              License: Public domain

              From handheld/shaders/lcd3x.slang in libretro's slang-shaders; ported to Metal for Texel \
              (Texel/Emulation/ScreenEffects.metal).
              """),
        .init(id: "dot", name: "dot", role: "Dot matrix screen effect", license: "Public domain",
              sourceURL: "https://github.com/libretro/slang-shaders", licenseFiles: [],
              notice: """
              Author: Themaister
              License: Public domain

              From handheld/shaders/dot.slang in libretro's slang-shaders; ported to Metal for Texel \
              (Texel/Emulation/ScreenEffects.metal).
              """),
        .init(id: "xbrz-freescale", name: "xBRZ freescale", role: "xBRZ smoothing screen effect", license: "MIT / GPL-3.0",
              sourceURL: "https://github.com/libretro/slang-shaders", licenseFiles: [],
              notice: """
              xBRZ freescale, based on Hyllian's xBR-vertex code and texel mapping.

              Copyright (C) 2011/2016 Hyllian - sergiogdb@gmail.com

              Permission is hereby granted, free of charge, to any person obtaining a copy of this software and \
              associated documentation files (the "Software"), to deal in the Software without restriction, including \
              without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell \
              copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the \
              following conditions:

              The above copyright notice and this permission notice shall be included in all copies or substantial \
              portions of the Software.

              THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT \
              LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO \
              EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER \
              IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE \
              USE OR OTHER DEALINGS IN THE SOFTWARE.

              This shader also uses code and/or concepts from xBRZ as it appears in the Desmume source code: part of \
              the HqMAME project, distributed under the GNU General Public License \
              (http://www.gnu.org/licenses/gpl-3.0). Copyright (C) Zenju (zenju AT gmx DOT de) - All Rights Reserved. \
              Additionally and as a special exception, the author gives permission to link the code of this program \
              with the MAME library (or with modified versions of MAME that use the same license as MAME), and \
              distribute linked combinations including the two. You must obey the GNU General Public License in all \
              respects for all of the code used other than MAME.

              From edge-smoothing/xbrz/shaders/xbrz-freescale.slang in libretro's slang-shaders; ported to Metal for \
              Texel (Texel/Emulation/ScreenEffects.metal).
              """),
        .init(id: "gambatte-format", name: "Gambatte save state format", role: "Reading Game Boy save states from other emulators",
              license: "GPL-2.0", sourceURL: "https://github.com/sinamas/gambatte", licenseFiles: [],
              notice: """
              Gambatte is a Game Boy and Game Boy Color emulator by Sindre Aamås and contributors, under version 2 of \
              the GNU General Public License.

              Texel reads the save states Gambatte writes (a list of labeled fields, described in \
              libgambatte/src/statesaver.cpp) to take out a game's own save. Texel's reader \
              (Texel/Import/OtherEmulatorState.swift) was written from that description; no Gambatte code is included.
              """),
        .init(id: "zipfoundation", name: "ZIPFoundation", role: "ZIP archive reading and writing", license: "MIT",
              sourceURL: "https://github.com/weichsel/ZIPFoundation", licenseFiles: []),
        .init(id: "rcheevos", name: "rcheevos 12.5.0", role: "RetroAchievements", license: "MIT",
              sourceURL: "https://github.com/RetroAchievements/rcheevos", licenseFiles: [],
              notice: """
              MIT License

              Copyright (c) 2018 RetroAchievements.org

              Permission is hereby granted, free of charge, to any person obtaining a copy of this software and \
              associated documentation files (the "Software"), to deal in the Software without restriction, including \
              without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell \
              copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the \
              following conditions:

              The above copyright notice and this permission notice shall be included in all copies or substantial \
              portions of the Software.

              THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT \
              LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO \
              EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER \
              IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE \
              USE OR OTHER DEALINGS IN THE SOFTWARE.

              Texel links rcheevos 12.5.0, unchanged (Tools/build_rcheevos.sh).
              """),
        .init(id: "swcompression", name: "SWCompression", role: "Compression utilities", license: "MIT",
              sourceURL: "https://github.com/tsolomko/SWCompression", licenseFiles: []),
        .init(id: "zstd", name: "Zstandard (zstd 1.5.7)", role: "Converting compressed Switch games (.nsz, .xcz)",
              license: "BSD-3-Clause", sourceURL: "https://github.com/facebook/zstd", licenseFiles: [],
              notice: """
              BSD License

              For Zstandard software

              Copyright (c) Meta Platforms, Inc. and affiliates. All rights reserved.

              Redistribution and use in source and binary forms, with or without modification, are permitted \
              provided that the following conditions are met:

               * Redistributions of source code must retain the above copyright notice, this list of conditions \
              and the following disclaimer.

               * Redistributions in binary form must reproduce the above copyright notice, this list of conditions \
              and the following disclaimer in the documentation and/or other materials provided with the distribution.

               * Neither the name Facebook, nor Meta, nor the names of its contributors may be used to endorse or \
              promote products derived from this software without specific prior written permission.

              THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR \
              IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND \
              FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR \
              CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL \
              DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, \
              DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER \
              IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF \
              THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

              Texel builds zstd's official single-file decompressor (zstddeclib.c) from the 1.5.7 release, \
              unchanged (Tools/nsz/fetch_zstd_decoder.sh).
              """),
    ]
}

struct LicensesView: View {
    var body: some View {
        List {
            Section {
                NavigationLink {
                    LicenseDetailView(component: .texel)
                } label: {
                    componentRow(.texel)
                }
            } header: {
                Text("Texel")
            } footer: {
                Text("Texel is free and open-source software licensed under the GNU General Public License v3.0.")
            }

            Section("Emulation cores") {
                ForEach(OpenSourceComponent.cores.filter(\.isShipped)) { component in
                    NavigationLink {
                        LicenseDetailView(component: component)
                    } label: {
                        componentRow(component)
                    }
                }
            }

            Section("Libraries") {
                ForEach(OpenSourceComponent.libraries) { component in
                    NavigationLink {
                        LicenseDetailView(component: component)
                    } label: {
                        componentRow(component)
                    }
                }
            }
        }
        .navigationTitle("Open-source licenses")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("settings.licenses.list")
    }

    private func componentRow(_ component: OpenSourceComponent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(component.name).font(.headline)
                Spacer(minLength: 4)
                Text(component.license)
                    .font(Theme.mono(11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            Text(component.role.localized)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

private struct LicenseDetailView: View {
    let component: OpenSourceComponent

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(component.name).font(Theme.display(20))
                    Text(component.role.localized).font(.subheadline).foregroundStyle(.secondary)
                    Text("License: \(component.license)").font(Theme.mono(12, weight: .semibold)).foregroundStyle(.secondary)
                    Link(component.sourceURL.absoluteString, destination: component.sourceURL)
                        .font(.footnote)
                }
                Divider()
                Text(component.bundledLicenseText())
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
        }
        .navigationTitle(component.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
