# XeniOS capability audit — Texel+ build 35

**Scope:** read-only architecture review. No functional Texel code or IPA has been changed.
**Target:** Texel+ 1.0.10 build 35, iPhone 17 Pro / iOS 27.3.

## Executive conclusion

The correct integration is one dedicated XeniOS engine framework behind a stable C ABI. Texel remains the library, importer, launcher and UI. XeniOS must not be treated as a Libretro core, and its standalone application must not be copied wholesale into Texel.

The existing bridge is a useful base: it already creates an XeniOS Emulator session, attaches the Texel-owned Metal surface, initializes the iOS host context, launches through XeniOS LaunchPath, registers touch input, routes keyboard/message prompts, creates/reuses local XAM profiles, and exposes ZAR conversion plus a basic XeFu readiness query.

The bridge does not yet expose the majority of XeniOS's native settings, system software, content management, patches, disc handling, or lifecycle operations.

## 1. Full Texel build35 inventory

A repository-wide scan found:
- 260 Swift files.
- 83 files referencing GameSystem.
- 323 literal GameSystem references.
- 42 system-dependent switch expressions.
- 418 console case-label hits.
- Additional GameSystem.allCases call sites feeding tabs, filters and settings.

Every one of the 42 switches must be classified before adding Xbox: explicit Xbox original/Xbox 360 behavior, deliberate generic fallback, or explicitly unsupported. The important files include GameSystem, RomIdentifier, GameImporter, Game, LibraryStore, GameLaunch, GameIdentifier, CoverArt, GameCompatibility, SystemFilesView, MappingStore, ConsoleControllerModels, PadStyle, GamePreferences, GameSaveFilesView, GameSaveFolder, GameCheats, GameAddOnsView, TexturePacks, GameLanguage, LinkCable, CrashReport, backup/import and cloud-sync code.

Texel build35 targets iOS 18.0. Its entitlements file declares increased memory limit and extended virtual addressing, but the final signing profile must grant them. XeniOS requires iOS 26 or later. We must test delayed framework loading before deciding whether Texel can keep an iOS 18 app minimum with XeniOS unavailable on older systems. Do not silently change the deployment target.

## 2. Xbox identification and launch

XeniOS LaunchPath already performs content-based routing:
- XEX/ELF executable detection.
- LIVE, CON and PIRS package inspection, including Xbox Original content type.
- XISO inspection for an original Xbox XBE.
- XBE executable launch.
- ZAR metadata inspection to distinguish XBE-based original Xbox content from XEX-based Xbox 360 content.

Original Xbox launch calls LaunchXboxOriginal and uses XeFu. Other supported content follows the normal Xbox 360 Xenia route.

This means both Texel systems should share one XeniOS player and one engine framework, while remaining separate library categories.

Critical classification bugs to avoid:
- Texel build35 sends an unrecognized ISO to PS2 by default.
- The old patch script maps every ZAR to Xbox 360, even though XeniOS can identify original Xbox ZAR content.
- The old linked-folder scanner labels ISO and ZAR as Xbox 360 from extension alone.
- Extracted folders must exclude XeFu system files such as xbox.xex, xefu*.xex and config_loader*.

Recommended C ABI addition: a content-inspection function returning detected console, title ID, media ID, executable name and container signature. Reuse XeniOS metadata readers and XBE detection rather than duplicating parsing in Swift. A manual Auto / Original Xbox / Xbox 360 override should only be available when metadata is inconclusive; it must not override a clear signature.

## 3. XeFu — original Xbox system software

XeniOS does not bundle an independent original Xbox emulator. Its own source states that original Xbox games run through the Xbox 360 XeFu compatibility environment. The user supplies the Compatibility folder from an Xbox 360 hard drive, including xbox.xex and XeFu builds.

XeniOS already provides the correct APIs:
- Read XeFu inventory and launcher names.
- Resolve and set the global default launcher.
- Read, set and clear a per-game launcher using title ID.
- Check readiness for a specific title ID.
- Install asynchronously with security-scoped access, progress, cancellation, replacement confirmation and a transactional folder swap.
- Remove the installed folder.

The native settings catalog already supports Automatic and per-game XeFu build selection. Reuse this implementation; do not write a second folder-copy mechanism in Texel.

The current bridge's no-argument XeFu readiness function is insufficient: native readiness accepts a title ID and validates the launcher selected by that game's configuration. Replace it with a title-aware query. Add a Texel Xbox Compatibility/System Software screen for installation, inventory, default build, per-game build and removal. Do not mark original Xbox ready merely because the framework exists.

## 4. Native XeniOS capabilities to expose

### Configuration and per-game settings
XeniOS has a data-driven settings catalog and validation/storage helpers. Its per-game page explicitly includes display, image quality, shader compilation, audio workarounds, GPU workarounds, memory/boot and game-code settings. It also has a separate XeFu build selector.

Best design: expose the native catalog and current values through the C ABI as versioned structured data. Texel renders its own controls and writes through XeniOS validation functions. Do not hardcode a second incomplete settings list. Per-game settings are keyed by Xenia title ID, not Texel UUID; persist title ID metadata and apply overrides before the engine setup stage that consumes them.

### Graphics
Reuse the native iOS Metal window, UIView surface, presenter and display-link path. The existing bridge's explicit presenter attachment is important; without it, frames may never reach the Texel surface.

Expose supported settings from the XeniOS catalog: frame-rate cap, FPS overlay, picture quality, MetalFX, anisotropic filtering, FXAA, shader cache, async shader compilation and per-title GPU compatibility workarounds. Do not create a second renderer or copy the XeniOS launcher UI.

### Audio
The current bridge hardcodes PHASE. XeniOS also exposes stereo SDL audio, volume, APU choice, queue depth, XMA decoder and dedicated XMA thread. PHASE head tracking depends on an entitlement. Expose the supported native choices and defaults; do not assume head tracking is available just because PHASE audio works.

### Touch and controllers
The current bridge registers XeniOS touch HID and routes guest text/message prompts to UIKit. A separate branch contains an Apple GameController-to-XInput driver, but it is not ready to copy unchanged:
- It can hide touch fallback devices when an Apple controller is connected.
- Its vibration method acknowledges requests without implementing rumble.
- Standard gamepad mapping still needs full trigger/shoulder validation.
- Four-slot enumeration and XInput button order need device testing.

The correct design combines touch and Apple controllers in one stable device list with disjoint slots, device-change callbacks, correct XInput A/B/X/Y and trigger axes, and honest rumble support reporting. Reuse XeniOS touch overlay settings for visibility, haptics and look sensitivity.

### Profiles, saves, DLC and updates
The current bridge exposes local XAM profile list/create/sign-in/delete callbacks and guest keyboard prompts. This is local/offline profile support, not Xbox Live authentication. A full profile picker and multi-player profile selection remain future work.

XeniOS's content-management APIs already cover installed title updates and DLC, linked/copied packages, save enumeration, save import/export and title-save removal. The current Texel C ABI does not expose these. Add them so Texel can manage Xbox content without inventing a second package or save format.

### Patches and compatibility
Reuse XeniOS's patcher, per-title patch discovery, validation and apply-state. Texel should display patch status and expose XeniOS patch choices. Keep Texel's Libretro cheat feature disabled for Xbox unless a compatible XeniOS patch route is provided.

### Multi-disc and lifecycle
XeniOS supports title-disc providers and disc insertion/ejection. The current bridge does not expose a disc provider or disc swapping. Add a provider backed by Texel disc sets.

The current C ABI supports create, attach, initialize, launch, detach and destroy, but lacks pause/resume and app lifecycle callbacks. Add pause/resume and clean shutdown for backgrounding, foregrounding, repeated launch and player dismissal. Keep save states disabled until same-title restore, memory, audio/GPU restore and background behavior are validated on-device.

## 5. CPU and JIT under LiveContainer

Console type, CPU mode and XeFu build must remain separate settings.

XeniOS supports ARM64 JIT and Interpreter. The current C ABI already accepts use_interpreter. One integration branch forces Interpreter; that is useful for diagnosis but must become a selectable mode with readiness checks before engine setup.

The upstream XeniOS built-in JIT helper explicitly detects LiveContainer and says it cannot start there; it directs users to StikDebug with LiveContainer's bundle-ID option. The helper also requires a packaged app extension and compatible signing. Do not bundle it in the first Texel integration. Keep external StikDebug/LiveContainer as the JIT route.

XeniOS 2.4.8 improved Interpreter performance substantially (release notes report about 2.5x over the prior Interpreter), so Interpreter is a more useful fallback, but it is not equivalent to JIT. Confirm actual JIT readiness before selecting the A64 backend.

## 6. Storage and linked folders

Keep XeniOS roots separate and persistent:
- Storage: config, profiles, XeFu, system software, patches and emulator state.
- Content: saves, title updates, DLC and installed packages.
- Cache: shaders and transient caches.

The current Swift player creates Application Support/XeniOS/{Storage,Content,Cache}. Preserve these between sessions and app updates. Texel's game files remain in Texel's Games library.

The existing linked-folder code should not be the primary import path yet. It classifies ISO/ZAR by extension, closes security scope before a returned candidate is launched, and network linked folders have known upstream issues. Use normal managed import first; add linked folders later with content inspection and a retained security-scope lease.

ZAR estimate/convert/progress/cancel/validate are already exposed. Convert only when required; do not convert every ISO or folder by default.

## 7. XeniOS version pin

The integration currently pins XeniOS commit ab7a8608fc9953f947c94114650cd7b50df20c10, release 2.4.5-12570 (20 Dec 2026).

The current stable release is 2.4.9-12718, commit c746871b762dc5464e6cfdddca658ea945dac78b (27 Dec 2026). GitHub comparison shows 148 commits and 300 changed files between the pin and this release, including substantial CPU/Interpreter, ARM64 JIT, Metal, audio, content and iOS lifecycle changes.

Do not move the production pin blindly. First build the existing C ABI host against 2.4.9 on an isolated upgrade-candidate branch, fix API/compile/link changes, run the host smoke test, inspect framework symbols/dependencies, then run the Texel source workflow. Keep the current known-good pin until the comparison passes.

Build only the engine framework and required host services—not a second XeniOS app. Keep the built-in JIT helper and iOS 27 crash reporter extension out of the first Texel package unless separately proven installable and useful with LiveContainer/AltStore.

## 8. Target architecture

| Texel library entry | XeniOS route | Requirement |
|---|---|---|
| Xbox original | LaunchPath → LaunchXboxOriginal → XeFu | User-installed Compatibility/XeFu folder |
| Xbox 360 | LaunchPath → XEX/XISO/ZAR/STFS | Game file and required per-title content |

One XeniOSPlayerView owns one engine session. Texel classifies content on import; XeniOS validates it again at launch. CPU mode, XeFu build, graphics/audio settings and per-game compatibility are independent controls.

Recommended Texel additions:
- Separate GameSystem cases for Xbox original and Xbox 360.
- Optional title ID/media ID and diagnostic manual classification override.
- Native XeniOS path-inspection API before Texel's generic ISO fallback.
- Shared XeniOS player for both systems.
- XeFu System Software screen.
- Per-game settings from the native config catalog.
- Add-ons/updates/saves UI backed by XeniOS content APIs.
- Controller, patch, multi-disc, pause/resume and diagnostics integration.

Do not advertise Libretro rewind, generic Texel save states, Nintendo BIOS files or Libretro cheats for XeniOS games until compatible implementations are proven.

## 9. Implementation gates

1. Complete repository-wide Texel audit.
2. Build the existing host against XeniOS 2.4.9 on an isolated upgrade branch.
3. Expand the C ABI: metadata, XeFu, config, content/saves, patches, multi-disc, CPU/JIT state and lifecycle.
4. Add both Xbox systems and content-based classification to Texel; update every affected switch.
5. Add Texel player, system software, per-game settings, add-ons, controller and diagnostics UI.
6. Validate known Xbox 360 and original Xbox titles on-device: video, audio, touch/controller, profiles, saves, XeFu selection, pause/resume, repeat launch/exit and memory.
7. Only replace a test IPA after every gate passes. Stable IPA, main and diagnostic branches remain untouched.

## Required acceptance checks

- Xbox 360 ISO is never silently classified as PS2.
- XBE/XISO/ZAR/STFS original Xbox content routes to XeFu when metadata says it is original Xbox.
- Xbox 360 ZAR remains Xbox 360.
- Original Xbox is not marked ready when its selected XeFu build is missing.
- Per-game XeFu choice persists and falls back safely if a build is removed.
- Touch controls and a paired controller coexist.
- Interpreter starts reliably without JIT; JIT is used only after external readiness is confirmed.
- Metal and audio stop cleanly on background and player dismissal.
- Profiles, saves, updates and DLC persist.
- Multi-disc change uses Texel's disc set.
- Diagnostics can be exported from the phone.

## References

- XeniOS source: https://github.com/xenios-jp/XeniOS
- XeniOS 2.4.9 release: https://github.com/xenios-jp/XeniOS/releases/tag/release-v2.4.9-build-12718
- Launch routing: https://github.com/xenios-jp/XeniOS/blob/c746871b762dc5464e6cfdddca658ea945dac78b/src/xenia/emulator.cc
- XeFu API: https://github.com/xenios-jp/XeniOS/blob/c746871b762dc5464e6cfdddca658ea945dac78b/src/xenia/ui/ios/launcher/ios_xefu.h
- Config catalog: https://github.com/xenios-jp/XeniOS/blob/c746871b762dc5464e6cfdddca658ea945dac78b/src/xenia/ui/ios/settings/ios_config_catalog.h
- Built-in JIT host: https://github.com/xenios-jp/XeniOS/blob/c746871b762dc5464e6cfdddca658ea945dac78b/src/xenia/ui/ios/launcher/ios_builtin_jit.mm
- XeniOS iOS setup: https://xenios.jp/docs/ios/getting-started
- LiveContainer JIT: https://livecontainer.github.io/docs/guides/jit-support
- StikDebug scripts: https://github.com/StikDebug/StikDebug/blob/main/SUPPORTED_APPS.md

This is an audit and implementation plan, not a claim that every listed service has already been integrated or validated in Texel.
