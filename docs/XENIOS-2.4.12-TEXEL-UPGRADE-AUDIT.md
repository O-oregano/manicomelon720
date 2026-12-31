# XeniOS 2.4.12 + Texel integration audit

## Scope and protected baseline

- Repository: `O-oregano/manicomelon720`
- Isolated branch: `audit/xenios-2.4.12-integration`
- Branch base: `1374e047fbecbd225dc7fa15f6955e7b89f6e3f8` (`diagnostic/236-baseline-menu-host`)
- Known-good Xbox Original reference: build #235, XeniOS source `c746871b762dc5464e6cfdddca658ea945dac78b`
- Latest diagnostic reference: build #237; Xbox Original menu returns, Xbox 360 freezes during `Emulator::Setup`.
- No changes are made to the protected functional branches.

## Upstream version selected for audit

- XeniOS 2.4.12, build 12763
- Exact source commit: `d2bf2ab1302b1a5ad5b03d892f88d6547ab5f1d5`
- Release tag: `release-v2.4.12-build-12763`
- Compared with the currently pinned 2.4.9 commit: 45 commits, 147 changed files.
- 2.4.12 includes the 2.4.10 and 2.4.11 engine changes; the 2.4.12-specific changes include interpreter fault isolation and updated game patches.

## Changes relevant to Texel

1. **iOS memory/JIT (2.4.10):** JIT code cache preparation reduced from 512 MB to 384 MB; the interpreter can borrow the held JIT address region for its large table. Preserve the external JIT preparation hook and validate its behavior with LiveContainer + StikDebug.
2. **Disc/VFS (2.4.10):** ISO disc images are read by offset instead of mapping the entire image. This is beneficial for iOS address-space limits, but does not by itself explain the #237 freeze because the log stops inside `Emulator::Setup`, before `LaunchPath` or disc mounting.
3. **CPU/ARM64:** extensive A64 backend, code-cache, compiler and interpreter changes. These are engine changes and should be taken together from the exact upstream commit, not cherry-picked piecemeal.
4. **HID:** upstream adds `DiscardKeystrokes()` forwarding for SDL physical controllers. Texel's extra GameController-to-XInput driver must forward this to its own driver too.
5. **VFS/kernel/audio/Metal:** additional upstream fixes should remain intact; do not reimplement or revert them in the host adapter.
6. **2.4.12:** improves error handling for guest memory faults in interpreter mode and updates game patches. It does not claim to fix JIT startup hangs.

## Adapter compatibility findings

- The build workflow currently pins XeniOS 2.4.9 and must be updated to the exact 2.4.12 commit.
- Workflow push trigger and job condition are separate allowlists; both must include the new audit branch, otherwise commits may not launch the intended build.
- Adapter patch scripts are order-dependent. In particular, `instrument_xenios_video.py` rewrites the iOS composite HID Setup block and introduces the `touch_result` anchor consumed by `apply_xenios_gamecontroller_bridge.py`. Preserve this order.
- `apply_xenios_platform_hint.py` modifies `emulator.h` and `emulator.cc`; the relevant launch signature and package-route anchors remain present in 2.4.12.
- `instrument_xenios_xbox_launch.py` anchors for the ZAR classification and XeFu mount contain escaped Windows paths. After decoding the Python string escapes, those anchors are present in 2.4.12.
- `apply_xenios_menu_host.py` forward declaration and private-host protocol anchors remain present in 2.4.12. Keep the existing host adapter conservative; don't reconnect UI actions that require XeniaViewController-owned services.
- The upstream `touch_hid_ios.cc` now includes a `DiscardKeystrokes()` override. The Texel composite driver must forward this to SDL and GameController, without discarding touch behavior.

## #237 setup freeze: diagnostic plan

The latest upstream `Emulator::Setup` has distinct stages:
1. memory allocation and `Memory::Initialize()`
2. CPU backend selection and `Processor::Setup()` (including A64/JIT backend initialization)
3. HID driver creation and `InputSystem::Setup()`
4. host media session
5. VFS and patcher creation
6. kernel state and HLE module loading
7. exception handler installation

Add low-overhead begin/end markers around these stages and inside `Processor::Setup` around backend and frontend initialization. Also instrument `SetupSubsystems()` around Metal graphics and audio setup. This will identify the last completed stage if a freeze remains, without changing launch routing.

## Required pre-build gates

- Confirm exact XeniOS HEAD SHA equals `d2bf2ab1302b1a5ad5b03d892f88d6547ab5f1d5`.
- Run adapter scripts in their established order and fail immediately on missing or duplicate anchors.
- Verify all custom iOS host source files are included in the framework target and the GameController framework is linked.
- Verify the Texel platform hint still routes Original Xbox through XeFu and forces Xbox 360 away from Original Xbox/XISO/ZAR detection.
- Verify the framework contains an arm64 binary and the public C ABI header before packaging.
- Do not run a build until all source/adapter checks pass.

## Test sequence

1. Build and test Xbox Original first: XeFu mount, automatic XEFU selection, native XeniOS menu, touch input, exit to Texel.
2. Test Xbox 360 separately: Setup-stage trace, game launch, Metal presentation, audio, native menu, exit to Texel.
3. Test Bluetooth and USB controllers separately; verify GameController enumeration, XInput state, hotplug and menu-to-game key discard.
4. Only after both platforms pass, expand menu services and Texel library/import features.

## Known limits

This audit is static source review, not an on-device validation. A successful GitHub Actions build proves compilation and packaging only; it does not prove Xbox Original/Xbox 360 runtime behavior on the user's iPhone.
