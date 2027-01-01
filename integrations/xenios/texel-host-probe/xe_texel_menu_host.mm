#import <UIKit/UIKit.h>

#include <algorithm>
#include <cstdint>
#include <string>
#include <vector>
#include <utility>

#include "xenia/emulator.h"
#include "xenia/ui/presenter.h"
#include "xenia/ui/ios/app/windowed_app_context_ios.h"
#import "xenia/ui/ios/app/ios_in_game_menu_overlay.h"
#import "xenia/ui/ios/game/ios_achievements_view_controller.h"
#import "xenia/ui/ios/settings/ios_settings_hub_view_controller.h"
#import "xenia/ui/ios/settings/ios_quick_settings_view_controller.h"
#import "xenia/ui/ios/shared/ios_view_helpers.h"
#import "xenia/ui/ios/touch/touch_controls_overlay_ios.h"

extern "C" void TexelIOSWindowDiagnosticCString(const char* event, const char* detail);

@interface TexelXeniOSMenuHost : UIViewController <XeniaIOSInGameMenuHost, UIAdaptivePresentationControllerDelegate>
- (instancetype)initWithContext:(xe::ui::IOSWindowedAppContext*)context
                   touchOverlay:(XeniaTouchControlsOverlayView*)touchOverlay;
- (void)showXboxMenu;
- (void)hideXboxMenu;
- (void)setGameTitle:(NSString*)title titleID:(uint32_t)titleID;
@end

@implementation TexelXeniOSMenuHost {
  xe::ui::IOSWindowedAppContext* context_;
  XeniaTouchControlsOverlayView* touch_overlay_;
  XeniaIOSInGameMenuOverlay* menu_;
  BOOL user_paused_;
  BOOL modal_presented_;
  uint32_t title_id_;
}

- (instancetype)initWithContext:(xe::ui::IOSWindowedAppContext*)context
                   touchOverlay:(XeniaTouchControlsOverlayView*)touchOverlay {
  self = [super initWithNibName:nil bundle:nil];
  if (self) {
    context_ = context;
    touch_overlay_ = touchOverlay;
  }
  return self;
}

- (void)loadView {
  UIView* root = [[UIView alloc] initWithFrame:CGRectZero];
  root.backgroundColor = UIColor.clearColor;
  root.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  root.userInteractionEnabled = NO;
  self.view = root;
  [root release];
}

- (void)viewDidLoad {
  [super viewDidLoad];
  menu_ = [[XeniaIOSInGameMenuOverlay alloc] initWithHost:self];
  menu_.frame = self.view.bounds;
  menu_.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  menu_.gameTitle = @"Xbox";
  menu_.sessionStartDate = [NSDate date];
  menu_.exitsToDashboard = NO;
  [self.view addSubview:menu_];

  // Live Log is removed from Texel's in-game Xbox menu. Opening Xenia's live
  // log presented another modal over the active title and destabilized sessions.
  [menu_ setActionHidden:YES forAction:XeniaIOSInGameMenuActionLiveLog];

  // These require online services or achievement callbacks not owned by Texel yet.
  [menu_ setActionEnabled:NO forAction:XeniaIOSInGameMenuActionFriends];
  [menu_ setActionEnabled:NO forAction:XeniaIOSInGameMenuActionMicrophone];
}

- (void)viewDidLayoutSubviews {
  [super viewDidLayoutSubviews];
  menu_.frame = self.view.bounds;
}

- (void)showXboxMenu {
  if (![NSThread isMainThread]) {
    dispatch_async(dispatch_get_main_queue(), ^{ [self showXboxMenu]; });
    return;
  }
  if (modal_presented_) return;
  self.view.userInteractionEnabled = YES;
  [touch_overlay_ setGameplayOverlayVisible:NO animated:YES];
  menu_.emulatorPaused = user_paused_;
  [menu_ setOverlayVisible:YES animated:YES completion:nil];
}

- (void)hideXboxMenu {
  if (![NSThread isMainThread]) {
    dispatch_async(dispatch_get_main_queue(), ^{ [self hideXboxMenu]; });
    return;
  }
  [menu_ setOverlayVisible:NO animated:YES completion:nil];
  self.view.userInteractionEnabled = NO;
  if (!modal_presented_) {
    [touch_overlay_ setGameplayOverlayVisible:YES animated:YES];
  }
}

- (void)setGameTitle:(NSString*)title titleID:(uint32_t)titleID {
  if (![NSThread isMainThread]) {
    NSString* copied = [title copy];
    dispatch_async(dispatch_get_main_queue(), ^{
      [self setGameTitle:copied titleID:titleID];
      [copied release];
    });
    return;
  }
  title_id_ = titleID;
  menu_.titleID = titleID;
  menu_.gameTitle = title.length ? title : @"Xbox";
}

- (void)hideInGameMenuOverlay {
  [self hideXboxMenu];
}

- (void)inGameEditControlsTapped {
  [self hideInGameMenuOverlay];
  [touch_overlay_ setEditingControlsEnabled:YES animated:YES];
}

- (void)inGamePauseTapped {
  user_paused_ = !user_paused_;
  menu_.emulatorPaused = user_paused_;
  if (context_) {
    context_->SetEmulationPaused(
        xe::ui::IOSWindowedAppContext::EmulationPauseReason::kUser, user_paused_);
  }
}

- (void)presentModalController:(UIViewController*)controller
                 preferredSize:(CGSize)size
                  taskSheet:(BOOL)taskSheet {
  if (!controller || modal_presented_) {
    [controller release];
    return;
  }
  modal_presented_ = YES;
  [self hideXboxMenu];
  [touch_overlay_ setGameplayOverlayVisible:NO animated:YES];

  UINavigationController* navigation =
      [[UINavigationController alloc] initWithRootViewController:controller];
  [controller release];
  navigation.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
  UIViewController* presenter = XETopPresenterAbove(self);
  if (!presenter || !XEPresentationIsIdle(presenter)) {
    modal_presented_ = NO;
    [navigation release];
    [touch_overlay_ setGameplayOverlayVisible:YES animated:YES];
    return;
  }
  if (taskSheet) {
    XEConfigureTaskSheet(navigation, self.view, size, NO);
  } else {
    XEConfigureDestinationPresentation(navigation, self.view, size, YES);
  }
  navigation.presentationController.delegate = self;
  [presenter presentViewController:navigation animated:YES completion:nil];
  [navigation release];
}

- (void)modalDidDismiss {
  modal_presented_ = NO;
  [touch_overlay_ setGameplayOverlayVisible:YES animated:YES];
}

- (void)presentationControllerDidDismiss:(UIPresentationController*)presentationController {
  (void)presentationController;
  [self modalDidDismiss];
}

- (void)inGameSettingsTapped {
  [self hideInGameMenuOverlay];
  __block TexelXeniOSMenuHost* weakSelf = self;
  XeniaSettingsStatusHandler status = ^(NSString* message) {
    if (message.length) {
      UIViewController* presenter = XETopPresenterAbove(weakSelf);
      XEPresentOKAlert(presenter, NSLocalizedString(@"XeniOS", nil), message);
    }
  };
  XeniaSettingsHubViewController* hub =
      [[XeniaSettingsHubViewController alloc] initWithAppContext:context_
                                                        onStatus:status
                                                  initialSection:XeniaSettingsInitialSectionMain];
  hub.showsCloseButton = YES;
  hub.noGameRunning = NO;
  hub.dismissalHandler = ^{ [weakSelf modalDidDismiss]; };
  hub.actionHandler = ^(XeniaSettingsHubAction action) {
    switch (action) {
      case XeniaSettingsHubActionEditTouchControls:
        [weakSelf inGameEditControlsTapped];
        break;
      case XeniaSettingsHubActionNone:
        break;
      default: {
        UIViewController* presenter = XETopPresenterAbove(weakSelf);
        XEPresentOKAlert(
            presenter, NSLocalizedString(@"Texel", nil),
            NSLocalizedString(@"La biblioteca, importación y almacenamiento se administran desde Texel. Esta acción no se ejecuta dentro de la partida.", nil));
        break;
      }
    }
  };
  [self presentModalController:hub preferredSize:CGSizeMake(620.0, 760.0) taskSheet:NO];
}

- (void)presentQuickSettings {
  [self hideInGameMenuOverlay];
  NSString* gameTitle = menu_.gameTitle.length ? menu_.gameTitle : @"Xbox";
  XeniaIOSQuickSettingsViewController* quick =
      [[XeniaIOSQuickSettingsViewController alloc] initWithGameTitleID:title_id_
                                                             gameTitle:gameTitle];
  quick.appContext = context_;
  quick.gameRunning = YES;
  quick.liveOverride = YES;
  quick.dismissalHandler = ^{ [self modalDidDismiss]; };
  [self presentModalController:quick preferredSize:CGSizeMake(480.0, 560.0) taskSheet:YES];
}

- (void)inGameLiveLogTapped {
  // Intentionally disabled in the Texel host. The menu action is hidden.
}

- (NSArray<XeniaIOSDisplayRow*>*)buildDisplayRows {
  NSMutableArray<XeniaIOSDisplayRow*>* rows = [NSMutableArray array];
  if (!context_) return rows;

  auto picture = context_->GetPicture();
  if (picture.available) {
    [rows addObject:[XeniaIOSDisplayRow headingWithTitle:NSLocalizedString(@"Picture", nil)]];
    NSMutableArray<NSString*>* options = [NSMutableArray arrayWithObject:NSLocalizedString(@"Auto", nil)];
    std::vector<std::string> qualities;
    qualities.push_back("auto");
    const char* labels[] = {"High", "Medium", "Original"};
    const char* values[] = {"high", "medium", "original"};
    for (int i = 0; i < 3; ++i) {
      if (picture.levels & (1u << i)) {
        [options addObject:NSLocalizedString([NSString stringWithUTF8String:labels[i]], nil)];
        qualities.emplace_back(values[i]);
      }
    }
    NSInteger selected = 0;
    if (!picture.chosen_auto) {
      for (size_t i = 1; i < qualities.size(); ++i) {
        if ((i - 1) == static_cast<size_t>(picture.level)) selected = static_cast<NSInteger>(i);
      }
    }
    __unsafe_unretained TexelXeniOSMenuHost* unsafeSelf = self;
    [rows addObject:[XeniaIOSDisplayRow
        choiceWithTitle:NSLocalizedString(@"Picture Quality", nil)
                 symbol:@"viewfinder"
                options:options
               selected:selected
                handler:^(NSInteger index) {
                  if (index >= 0 && index < static_cast<NSInteger>(qualities.size())) {
                    context_->SetPictureQuality(qualities[static_cast<size_t>(index)]);
                  }
                  [unsafeSelf refreshInGameDisplayMenu];
                }]];
  }

  if (context_->IsUpscalingAvailable()) {
    const BOOL temporal = context_->IsTemporalUpscalingAvailable();
    NSMutableArray<NSString*>* options = [NSMutableArray arrayWithObjects:@"Off", @"MetalFX", nil];
    if (temporal) [options addObject:NSLocalizedString(@"Temporal", nil)];
    const int mode = std::clamp(context_->GetUpscalingMode(), 0, static_cast<int>(options.count) - 1);
    __unsafe_unretained TexelXeniOSMenuHost* unsafeSelf = self;
    [rows addObject:[XeniaIOSDisplayRow
        choiceWithTitle:NSLocalizedString(@"Upscaling", nil)
                 symbol:@"arrow.up.left.and.arrow.down.right"
                options:options
               selected:mode
                handler:^(NSInteger index) {
                  context_->SetUpscalingMode(static_cast<int>(index));
                  [unsafeSelf refreshInGameDisplayMenu];
                }]];
  }

  [rows addObject:[XeniaIOSDisplayRow headingWithTitle:NSLocalizedString(@"Performance", nil)]];
  if (context_->IsFrameRateLimitAvailable()) {
    const uint32_t current = context_->GetFrameRateLimit();
    const NSInteger maximum = UIScreen.mainScreen.maximumFramesPerSecond ?: 60;
    NSMutableArray<NSString*>* labels = [NSMutableArray array];
    std::vector<uint32_t> limits;
    const uint32_t candidates[] = {0, 120, 60, 30};
    for (uint32_t limit : candidates) {
      if (limit && limit > static_cast<uint32_t>(maximum)) continue;
      limits.push_back(limit);
      [labels addObject:limit ? [NSString stringWithFormat:@"%u", limit]
                              : NSLocalizedString(@"Screen", nil)];
    }
    NSInteger selected = 0;
    bool found = false;
    for (size_t i = 0; i < limits.size(); ++i) {
      if (limits[i] == current) { selected = static_cast<NSInteger>(i); found = true; break; }
    }
    if (!found) {
      limits.push_back(current);
      [labels addObject:[NSString stringWithFormat:@"%u", current]];
      selected = static_cast<NSInteger>(limits.size() - 1);
    }
    __unsafe_unretained TexelXeniOSMenuHost* unsafeSelf = self;
    [rows addObject:[XeniaIOSDisplayRow
        choiceWithTitle:NSLocalizedString(@"Frame Rate Limit (FPS)", nil)
                 symbol:@"speedometer"
                options:labels
               selected:selected
                handler:^(NSInteger index) {
                  if (index >= 0 && index < static_cast<NSInteger>(limits.size())) {
                    context_->SetFrameRateLimit(limits[static_cast<size_t>(index)]);
                  }
                  [unsafeSelf refreshInGameDisplayMenu];
                }]];
  }

  const BOOL fpsOn = xe::ui::Presenter::IsFrameRateOverlayOn();
  __unsafe_unretained TexelXeniOSMenuHost* unsafeSelf = self;
  [rows addObject:[XeniaIOSDisplayRow
      switchWithTitle:NSLocalizedString(@"FPS Counter", nil)
               symbol:@"speedometer"
             subtitle:nil
                   on:fpsOn
              enabled:YES
              handler:^(BOOL on) {
                xe::ui::Presenter::SetFrameRateOverlay(on);
                [unsafeSelf refreshInGameDisplayMenu];
              }]];
  if (fpsOn) {
    using Corner = xe::ui::Presenter::FrameRateOverlayCorner;
    const std::vector<Corner> corners = {
        Corner::kTopLeft, Corner::kTopRight, Corner::kBottomLeft, Corner::kBottomRight};
    const Corner current = xe::ui::Presenter::GetFrameRateOverlayCorner();
    NSInteger selectedCorner = 0;
    for (NSInteger i = 0; i < 4; ++i) {
      if (corners[static_cast<size_t>(i)] == current) selectedCorner = i;
    }
    [rows addObject:[XeniaIOSDisplayRow
        choiceWithTitle:NSLocalizedString(@"FPS Counter Position", nil)
                 symbol:@"rectangle.inset.topleft.filled"
                options:@[
                  NSLocalizedString(@"Top Left", nil), NSLocalizedString(@"Top Right", nil),
                  NSLocalizedString(@"Bottom Left", nil), NSLocalizedString(@"Bottom Right", nil)
                ]
               selected:selectedCorner
                handler:^(NSInteger index) {
                  if (index >= 0 && index < 4) {
                    xe::ui::Presenter::SetFrameRateOverlayCorner(corners[static_cast<size_t>(index)]);
                  }
                  [unsafeSelf refreshInGameDisplayMenu];
                }]];
  }

  [rows addObject:[XeniaIOSDisplayRow
      switchWithTitle:NSLocalizedString(@"Letterbox", nil)
               symbol:@"rectangle.center.inset.filled"
             subtitle:nil
                   on:context_->GetPresentLetterbox()
              enabled:YES
              handler:^(BOOL on) {
                context_->SetPresentLetterbox(on);
                [unsafeSelf refreshInGameDisplayMenu];
              }]];

  const BOOL capped = context_->GetGuestDisplayRefreshCap();
  [rows addObject:[XeniaIOSDisplayRow
      switchWithTitle:NSLocalizedString(@"Emulated Display Uncapped", nil)
               symbol:@"speedometer"
             subtitle:nil
                   on:!capped
              enabled:YES
              handler:^(BOOL on) {
                context_->SetGuestDisplayRefreshCap(!on);
                [unsafeSelf refreshInGameDisplayMenu];
              }]];

  if (context_->CanCaptureFrameTrace()) {
    [rows addObject:[XeniaIOSDisplayRow headingWithTitle:@"GPU Lab"]];
    [rows addObject:[XeniaIOSDisplayRow
        actionWithTitle:NSLocalizedString(@"Capture Frame for GPU Lab", nil)
                 symbol:@"film.stack"
                enabled:YES
                handler:^{
                  const std::string path = context_->CaptureFrameTrace();
                  UIViewController* presenter = XETopPresenterAbove(unsafeSelf);
                  XEPresentOKAlert(presenter, NSLocalizedString(@"GPU Lab", nil),
                      path.empty() ? NSLocalizedString(@"No se pudo capturar el frame.", nil)
                                   : [NSString stringWithUTF8String:path.c_str()]);
                }]];
  }
  return rows;
}

- (void)refreshInGameDisplayMenu {
  [menu_ setDisplayRows:[self buildDisplayRows]];
}

- (void)inGameAchievementsTapped {
  [self hideInGameMenuOverlay];
  XeniaAchievementsViewController* achievements =
      [[XeniaAchievementsViewController alloc] initWithAppContext:context_
                                                        userIndex:0
                                                          titleID:title_id_];
  achievements.dismissalHandler = ^{ [self modalDidDismiss]; };
  [self presentModalController:achievements
                 preferredSize:CGSizeMake(560.0, 620.0)
                     taskSheet:YES];
}

- (void)acceptLiveInvite:(XeniaLiveInvite*)invite { (void)invite; }
- (void)joinLiveFriend:(XeniaLiveFriend*)peer { (void)peer; }

- (void)exitGameTapped:(UIButton*)sender {
  (void)sender;
  [self hideInGameMenuOverlay];
  const bool accepted = context_ && context_->TerminateCurrentGame();
  TexelIOSWindowDiagnosticCString(
      "xenios_menu_exit_request", accepted ? "Safe title stop accepted" : "Safe title stop rejected");
  if (!accepted) {
    UIViewController* presenter = XETopPresenterAbove(self);
    XEPresentOKAlert(presenter, NSLocalizedString(@"XeniOS", nil),
        NSLocalizedString(@"No se pudo iniciar el cierre seguro de la partida.", nil));
  }
}

- (void)exitGameToDashboard {
  [self exitGameTapped:nil];
}

- (void)dealloc {
  if (user_paused_ && context_) {
    context_->SetEmulationPaused(
        xe::ui::IOSWindowedAppContext::EmulationPauseReason::kUser, false);
  }
  [menu_ release];
  [super dealloc];
}
@end

extern "C" void* xe_texel_menu_host_attach(
    void* view_controller, xe::ui::IOSWindowedAppContext* context,
    XeniaTouchControlsOverlayView* touch_overlay) {
  if (!view_controller || !context || !touch_overlay || ![NSThread isMainThread]) {
    return nullptr;
  }
  UIViewController* parent = (UIViewController*)view_controller;
  TexelXeniOSMenuHost* host =
      [[TexelXeniOSMenuHost alloc] initWithContext:context touchOverlay:touch_overlay];
  [parent addChildViewController:host];
  host.view.frame = parent.view.bounds;
  host.view.autoresizingMask =
      UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  [parent.view addSubview:host.view];
  [host didMoveToParentViewController:parent];
  return host;
}

extern "C" void xe_texel_menu_host_detach(void* opaque_host) {
  TexelXeniOSMenuHost* host = (TexelXeniOSMenuHost*)opaque_host;
  if (!host) return;
  [host hideInGameMenuOverlay];
  [host willMoveToParentViewController:nil];
  [host.view removeFromSuperview];
  [host removeFromParentViewController];
  [host release];
}

extern "C" void xe_texel_menu_host_show(void* opaque_host) {
  [(TexelXeniOSMenuHost*)opaque_host showXboxMenu];
}
extern "C" void xe_texel_menu_host_hide(void* opaque_host) {
  [(TexelXeniOSMenuHost*)opaque_host hideXboxMenu];
}
extern "C" void xe_texel_menu_host_set_title(void* opaque_host, const char* title,
                                               uint32_t title_id) {
  NSString* value = [[NSString alloc] initWithUTF8String:title ? title : "Xbox"];
  [(TexelXeniOSMenuHost*)opaque_host setGameTitle:value titleID:title_id];
  [value release];
}
