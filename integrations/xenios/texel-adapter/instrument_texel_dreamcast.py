#!/usr/bin/env python3
"""Add low-overhead, Dreamcast-only runtime diagnostics to Texel build 35."""
from pathlib import Path

ROOT = Path(__import__("os").environ["TEXEL_ROOT"])
SESSION = ROOT / "Texel/Emulation/EmulatorSession.swift"
HOST = ROOT / "Texel/Emulation/EmulatorSession.swift"

def replace_once(source: str, old: str, new: str, label: str) -> str:
    count = source.count(old)
    if count != 1:
        raise SystemExit(f"{label}: expected exactly one insertion point, found {count}")
    return source.replace(old, new, 1)

source = SESSION.read_text()

source = replace_once(
    source,
    "private let videoCallback: RetroVideoRefresh = { data, width, height, pitch in\n",
    "private let videoCallback: RetroVideoRefresh = { data, width, height, pitch in\n"
    "    activeSession?.recordDiagnosticVideoCallback(width: Int(width), height: Int(height), hasFrame: data != nil)\n",
    "video callback counter"
)

source = replace_once(
    source,
    "    @ObservationIgnored private(set) var frameCount = 0\n",
    "    @ObservationIgnored private(set) var frameCount = 0\n"
    "    @ObservationIgnored private var diagnosticVideoCallbacks: UInt64 = 0\n"
    "    @ObservationIgnored private var diagnosticVideoFrames: UInt64 = 0\n"
    "    @ObservationIgnored private var diagnosticLastVideoWidth = 0\n"
    "    @ObservationIgnored private var diagnosticLastVideoHeight = 0\n"
    "\n"
    "    /// Called by libretro's C callback; counters are read by the emulation thread once per second.\n"
    "    func recordDiagnosticVideoCallback(width: Int, height: Int, hasFrame: Bool) {\n"
    "        guard input.system == .dreamcast else { return }\n"
    "        diagnosticVideoCallbacks &+= 1\n"
    "        if hasFrame { diagnosticVideoFrames &+= 1 }\n"
    "        diagnosticLastVideoWidth = width\n"
    "        diagnosticLastVideoHeight = height\n"
    "    }\n",
    "Dreamcast callback counters"
)

source = replace_once(
    source,
    "        playlistDiscNumbers = discNumbers\n",
    "        playlistDiscNumbers = discNumbers\n"
    "        diagnosticVideoCallbacks = 0\n"
    "        diagnosticVideoFrames = 0\n"
    "        diagnosticLastVideoWidth = 0\n"
    "        diagnosticLastVideoHeight = 0\n"
    "        if game.system == .dreamcast {\n"
    "            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])\n"
    "            NSLog(\"texel-dc launch title=%@ file=%@ ext=%@ exists=%@ regular=%@ size=%lld path=%@\",\n"
    "                  game.title, fileURL.lastPathComponent, fileURL.pathExtension,\n"
    "                  FileManager.default.fileExists(atPath: fileURL.path) ? \"yes\" : \"no\",\n"
    "                  values?.isRegularFile == true ? \"yes\" : \"no\",\n"
    "                  Int64(values?.fileSize ?? -1), fileURL.path)\n"
    "            if fileURL.pathExtension.lowercased() == \"m3u\",\n"
    "               let playlist = try? String(contentsOf: fileURL, encoding: .utf8) {\n"
    "                NSLog(\"texel-dc playlist=%@\", playlist.replacingOccurrences(of: \"\\n\", with: \" | \"))\n"
    "            }\n"
    "        }\n",
    "Dreamcast launch metadata"
)

source = replace_once(
    source,
    "            LibretroHost.prepare(for: kind, overrides: launchOptions)\n",
    "            LibretroHost.prepare(for: kind, overrides: launchOptions)\n"
    "            if kind == .flycast {\n"
    "                let options = launchOptions.keys.sorted().map { \"\\($0)=\\(launchOptions[$0] ?? \"\")\" }.joined(separator: \",\")\n"
    "                NSLog(\"texel-dc core=flycast framework=%@ needsFullPath=%@ options=%@\",\n"
    "                      kind.frameworkName, kind.needsFullPath ? \"yes\" : \"no\", options)\n"
    "            }\n",
    "Dreamcast core options"
)

source = replace_once(
    source,
    "            let loaded = fileURL.path.withCString { path in\n",
    "            let loadStarted = CACurrentMediaTime()\n"
    "            if kind == .flycast {\n"
    "                NSLog(\"texel-dc retro_load_game begin pathExists=%@ size=%lld\",\n"
    "                      FileManager.default.fileExists(atPath: fileURL.path) ? \"yes\" : \"no\",\n"
    "                      Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1))\n"
    "            }\n"
    "            let loaded = fileURL.path.withCString { path in\n",
    "Dreamcast load begin"
)

source = replace_once(
    source,
    "            guard loaded else {\n",
    "            if kind == .flycast {\n"
    "                NSLog(\"texel-dc retro_load_game result=%@ elapsed=%.3f\", loaded ? \"true\" : \"false\", CACurrentMediaTime() - loadStarted)\n"
    "            }\n"
    "            guard loaded else {\n",
    "Dreamcast load result"
)

source = replace_once(
    source,
    "            fps = av.fps > 1 ? av.fps : 60\n",
    "            fps = av.fps > 1 ? av.fps : 60\n"
    "            if kind == .flycast {\n"
    "                NSLog(\"texel-dc av fps=%.3f sampleRate=%.1f base=%ux%u max=%ux%u aspect=%.4f\",\n"
    "                      av.fps, av.sampleRate, av.baseWidth, av.baseHeight, av.maxWidth, av.maxHeight, av.aspectRatio)\n"
    "            }\n",
    "Dreamcast AV information"
)

source = replace_once(
    source,
    "                    DispatchQueue.main.async { [weak self] in\n                        self?.measuredFPS = measured\n",
    "                    if input.system == .dreamcast {\n"
    "                        NSLog(\"texel-dc progress runFrames=%d fps=%.1f videoCallbacks=%llu videoFrames=%llu lastVideo=%dx%d audioFrames=%d memMB=%llu\",\n"
    "                              frameCount, measured, diagnosticVideoCallbacks, diagnosticVideoFrames,\n"
    "                              diagnosticLastVideoWidth, diagnosticLastVideoHeight, audio.totalFrames,\n"
    "                              MemoryInfo.footprint >> 20)\n"
    "                    }\n"
    "                    DispatchQueue.main.async { [weak self] in\n                        self?.measuredFPS = measured\n",
    "Dreamcast runtime progress"
)

SESSION.write_text(source)
print("Dreamcast runtime diagnostics applied.")
print("Postconditions:")
for token in [
    "texel-dc launch title=",
    "texel-dc playlist=",
    "texel-dc core=flycast",
    "texel-dc retro_load_game begin",
    "texel-dc retro_load_game result=",
    "texel-dc av fps=",
    "texel-dc progress runFrames=",
    "recordDiagnosticVideoCallback",
]:
    if token not in source:
        raise SystemExit(f"Missing postcondition: {token}")
    print("  OK", token)
