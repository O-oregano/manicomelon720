#import <UIKit/UIKit.h>

#include <dispatch/dispatch.h>

#import "xenia/ui/ios/app/ios_in_game_menu_overlay.h"
#import "xenia/ui/ios/shared/ios_alert_actions.h"
#import "xenia/ui/ios/touch/touch_controls_overlay_ios.h"

#include "xenia/ui/ios/app/windowed_app_context_ios.h"

@interface TexelXeniOSMenuHost : UIViewController <XeniaIOSInGameMenuHost>
- (instancetype)initWithContext:(xe::ui::IOSWindowedAppContext*)context
                   touchOverlay:(XeniaTouchControlsOverlayView*)touchOverlay;
- (void)showXboxMenu;
- (void)hideXboxMenu;
- (void)setGameTitle:(NSString*)title;
@end

@implementation TexelXeniOSMenuHost {
  xe::ui::IOSWindowedAppContext* context_;
  XeniaTouchControlsOverlayView* touch_overlay_;
  XeniaIOSInGameMenuOverlay* menu_;
  BOOL user_paused_;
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

  // These pages depend on XeniaViewController-owned services. Keep the native
  // XeniOS menu's appearance, while disabling actions the Texel host cannot
  // honestly service yet.
  [menu_ setActionEnabled:NO forAction:XeniaIOSInGameMenuActionAchievements];
  [menu_ setActionEnabled:NO forAction:XeniaIOSInGameMenuActionDisplay];
  [menu_ setActionEnabled:NO forAction:XeniaIOSInGameMenuActionSettings];
  [menu_ setActionEnabled:NO forAction:XeniaIOSInGameMenuActionLiveLog];
  [menu_ setActionEnabled:NO forAction:XeniaIOSInGameMenuActionGraphics];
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
  self.view.userInteractionEnabled = YES;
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
}

- (void)setGameTitle:(NSString*)title {
  if (![NSThread isMainThread]) {
    NSString* copied = [title copy];
    dispatch_async(dispatch_get_main_queue(), ^{
      [self setGameTitle:copied];
      [copied release];
    });
    return;
  }
  menu_.gameTitle = title.length ? title : @"Xbox";
}

- (void)hideInGameMenuOverlay {
  if (user_paused_) {
    user_paused_ = NO;
    context_->SetEmulationPaused(
        xe::ui::IOSWindowedAppContext::EmulationPauseReason::kUser, false);
  }
  menu_.emulatorPaused = NO;
  [self hideXboxMenu];
}

- (void)inGameEditControlsTapped {
  [self hideInGameMenuOverlay];
  [touch_overlay_ setEditingControlsEnabled:YES animated:YES];
}

- (void)inGamePauseTapped {
  user_paused_ = !user_paused_;
  menu_.emulatorPaused = user_paused_;
  context_->SetEmulationPaused(
      xe::ui::IOSWindowedAppContext::EmulationPauseReason::kUser, user_paused_);
}

- (void)inGameAchievementsTapped {}
- (void)inGameSettingsTapped {}
- (void)presentQuickSettings {}
- (void)inGameLiveLogTapped {}
- (void)refreshInGameDisplayMenu {
  [menu_ setDisplayRows:@[]];
}
- (void)acceptLiveInvite:(XeniaLiveInvite*)invite { (void)invite; }
- (void)joinLiveFriend:(XeniaLiveFriend*)peer { (void)peer; }

- (void)exitGameTapped:(UIButton*)sender {
  (void)sender;
  [self hideInGameMenuOverlay];
  dispatch_async(dispatch_get_main_queue(), ^{
    [[NSNotificationCenter defaultCenter]
        postNotificationName:@"TexelXeniOSExitToLibrary" object:nil];
  });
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
extern "C" void xe_texel_menu_host_set_title(void* opaque_host, const char* title) {
  NSString* value = [[NSString alloc] initWithUTF8String:title ? title : "Xbox"];
  [(TexelXeniOSMenuHost*)opaque_host setGameTitle:value];
  [value release];
}
