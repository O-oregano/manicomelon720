# XeniOS profile and guest-keyboard bridge

## Goal

Reuse XeniOS' own Xbox 360 profile implementation from Texel instead of creating a second profile format or a parallel emulator-side account store.

## Current implementation in this branch

- The Texel host bridge accesses the XAM `ProfileManager` after `Emulator::SetupSubsystems()`.
- It registers profile-list, profile-create, profile-sign-in, profile-delete, and title-open callbacks on `IOSWindowedAppContext`.
- If a title requests the XAM sign-in UI and no local profile exists, the host asks for a local gamertag, creates it through `ProfileManager::CreateProfile`, and signs it into the requested player slot.
- Existing local profiles are reused and signed in rather than duplicated.
- XeniOS' `PromptKeyboardUI` callback is connected to a UIKit text prompt. The text is returned to XAM, which writes it into the guest buffer.
- XeniOS' message-box callback is connected to a UIKit alert.
- Profile files and title data remain under the persistent XeniOS content directory supplied by Texel.

## Important boundaries

- This is a local/offline profile bridge. It does not claim Xbox Live authentication or online services.
- No Xbox 360 BIOS is required for this HLE path. System files that a specific game or XeniOS feature requires remain a separate compatibility question.
- The first sign-in implementation automatically reuses the first saved profile when several exist. A full profile picker and profile-management screen are future UI work.
- Multiplayer sign-in requests are not fully handled yet; the first implementation targets the primary local player.
- The UIKit prompt must be invoked from a non-main guest thread, matching XeniOS' native iOS XAM prompt contract.

## Device validation checklist

1. Build the unsigned IPA from this branch and install it with AltStore.
2. Launch an Xbox 360 title that requests profile sign-in.
3. With no existing profile, verify that the native iOS text prompt appears and accepts a gamertag.
4. Verify diagnostics include `xenios_profile_created`, `xenios_profile_signed_in`, and `xenios_profile_services_ready`.
5. Relaunch the same title and verify that the saved profile is reused without asking to create it again.
6. Trigger an in-game text-entry request and verify the keyboard returns the entered text to the game.
7. Confirm the game advances beyond its sign-in/start screen and can save/load progress.

A successful archive is only a build result. Profile creation, sign-in, text return, and game progression must all be confirmed on the iPhone before this work is considered complete.
