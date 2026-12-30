#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <string>

#include "xenia/hid/touch/touch_layout_ios.h"
#import "xenia/ui/ios/shared/ios_status_toast.h"
#import "xenia/ui/ios/touch/touch_controls_overlay_ios.h"
#import "xenia/ui/ios/touch/touch_layout_ui_coordinator_ios.h"

@interface TexelTouchLayoutHost : NSObject <XeniaIOSTouchLayoutUICoordinatorHost, UIDocumentPickerDelegate>
- (instancetype)initWithRuntime:(xe::hid::touch::IOSTouchRuntimeModel*)runtime
                 viewController:(UIViewController*)viewController;
- (XeniaIOSTouchLayoutUICoordinator*)coordinator;
- (void)setOverlay:(XeniaTouchControlsOverlayView*)overlay;
- (void)enableEditor;
- (void)applyDefaultLayout;
@end

@implementation TexelTouchLayoutHost {
  xe::hid::touch::IOSTouchRuntimeModel* runtime_;
  XeniaTouchControlsOverlayView* overlay_;
  UIViewController* view_controller_;
  XeniaIOSTouchLayoutUICoordinator* coordinator_;
  UIButton* editor_button_;
  BOOL modal_pending_;
  std::string active_local_id_;
}

- (instancetype)initWithRuntime:(xe::hid::touch::IOSTouchRuntimeModel*)runtime
                 viewController:(UIViewController*)viewController {
  self = [super init];
  if (self) {
    runtime_ = runtime;
    view_controller_ = viewController;
    coordinator_ = [[XeniaIOSTouchLayoutUICoordinator alloc] initWithHost:self];
    [coordinator_ applyLayoutModelForTitleID:0];
    editor_button_ = [UIButton buttonWithType:UIButtonTypeSystem];
    [editor_button_ setTitle:@"Controls" forState:UIControlStateNormal];
    editor_button_.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    [editor_button_ setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    editor_button_.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.72];
    editor_button_.layer.cornerRadius = 16.0;
    editor_button_.contentEdgeInsets = UIEdgeInsetsMake(8, 13, 8, 13);
    [editor_button_ addTarget:self action:@selector(enableEditor)
             forControlEvents:UIControlEventTouchUpInside];
    editor_button_.translatesAutoresizingMaskIntoConstraints = NO;
    [viewController.view addSubview:editor_button_];
    [NSLayoutConstraint activateConstraints:@[
      [editor_button_.leadingAnchor constraintEqualToAnchor:viewController.view.safeAreaLayoutGuide.leadingAnchor constant:12],
      [editor_button_.topAnchor constraintEqualToAnchor:viewController.view.safeAreaLayoutGuide.topAnchor constant:10]
    ]];

  }
  return self;
}

- (void)dealloc {
  overlay_.doneEditingHandler = nil;
  [coordinator_ release];
  [editor_button_ removeFromSuperview];
  [super dealloc];
}

- (XeniaIOSTouchLayoutUICoordinator*)coordinator { return coordinator_; }

- (void)setOverlay:(XeniaTouchControlsOverlayView*)overlay {
  overlay_ = overlay;
  [view_controller_.view bringSubviewToFront:editor_button_];
  __unsafe_unretained TexelTouchLayoutHost* weakSelf = self;
  overlay_.doneEditingHandler = ^{
    [weakSelf->overlay_ setEditingControlsEnabled:NO animated:YES];
    weakSelf->editor_button_.hidden = NO;
  };
}

- (void)applyDefaultLayout { [coordinator_ applyLayoutModelForTitleID:0]; }

- (void)enableEditor {
  editor_button_.hidden = YES;
  [overlay_ setEditingControlsEnabled:YES animated:YES];
}

- (xe::hid::touch::IOSTouchRuntimeModel*)touchLayoutCoordinatorRuntimeModel { return runtime_; }
- (uint32_t)touchLayoutCoordinatorActiveTitleID { return 0; }
- (std::string)touchLayoutCoordinatorActiveLocalID { return active_local_id_; }
- (void)touchLayoutCoordinatorSetActiveLocalID:(const std::string&)localID { active_local_id_ = localID; }
- (BOOL)touchLayoutCoordinatorGameRunning { return YES; }
- (BOOL)touchLayoutCoordinatorCanPresentPendingInstall {
  return view_controller_.view.window &&
      UIApplication.sharedApplication.applicationState == UIApplicationStateActive &&
      !view_controller_.presentedViewController;
}
- (UIViewController*)touchLayoutCoordinatorTopPresenter {
  UIViewController* presenter = view_controller_;
  while (presenter.presentedViewController) presenter = presenter.presentedViewController;
  return presenter;
}
- (void)touchLayoutCoordinatorSetGameplayModalPresentationPending:(BOOL)pending {
  modal_pending_ = pending;
}
- (void)touchLayoutCoordinatorUpdateTouchOverlayVisibilityAnimated:(BOOL)animated {
  [overlay_ setGameplayOverlayVisible:!modal_pending_ animated:animated];
}
- (void)touchLayoutCoordinatorRefreshTouchOverlayLayoutModel { [overlay_ refreshLayoutModel]; }
- (BOOL)touchLayoutCoordinatorIsShowingLayoutLibrary { return overlay_.isShowingLayoutLibrary; }
- (void)touchLayoutCoordinatorShowLayoutLibraryWithItems:(NSArray<XeniaTouchLayoutLibraryItem*>*)items
                                   currentLayoutLocalID:(NSString*)currentLayoutLocalID {
  [overlay_ showLayoutLibraryWithItems:items currentLayoutLocalID:currentLayoutLocalID];
}
- (void)touchLayoutCoordinatorSetStatusText:(NSString*)text style:(XeniaIOSStatusToastStyle)style {
  (void)text; (void)style;
}
- (void)touchLayoutCoordinatorPresentAlertWithTitle:(NSString*)title message:(NSString*)message {
  UIAlertController* alert = [UIAlertController alertControllerWithTitle:title message:message
      preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
  [[self touchLayoutCoordinatorTopPresenter] presentViewController:alert animated:YES completion:nil];
}
- (void)touchLayoutCoordinatorPresentKeyboardPromptWithTitle:(NSString*)title
                                                 description:(NSString*)description
                                                  defaultText:(NSString*)defaultText
                                                   completion:(void (^)(BOOL, NSString*))completion {
  UIAlertController* alert = [UIAlertController alertControllerWithTitle:title message:description
      preferredStyle:UIAlertControllerStyleAlert];
  [alert addTextFieldWithConfigurationHandler:^(UITextField* field) { field.text = defaultText ?: @""; }];
  [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel
      handler:^(__unused UIAlertAction* action) { if (completion) completion(YES, @""); }]];
  [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault
      handler:^(__unused UIAlertAction* action) {
        if (completion) completion(NO, alert.textFields.firstObject.text ?: @"");
      }]];
  [[self touchLayoutCoordinatorTopPresenter] presentViewController:alert animated:YES completion:nil];
}
- (void)touchLayoutCoordinatorOpenTouchLayoutFileImportPicker {
  UIDocumentPickerViewController* picker =
      [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeData]];
  picker.delegate = self;
  picker.allowsMultipleSelection = NO;
  [[self touchLayoutCoordinatorTopPresenter] presentViewController:picker animated:YES completion:nil];
  [picker release];
}
- (void)touchLayoutCoordinatorEvaluateAutomaticStikDebugJITHandoffIfNeeded {}
- (void)documentPicker:(UIDocumentPickerViewController*)controller
    didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
  (void)controller;
  NSURL* url = urls.firstObject;
  if (url) [coordinator_ importLayoutAtURL:url];
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)controller {
  (void)controller;
  [coordinator_ presentPendingInstallIfReady];
}
@end

extern "C" void* xe_texel_touch_layout_host_create(
    xe::hid::touch::IOSTouchRuntimeModel* runtime, UIViewController* view_controller) {
  if (!runtime || !view_controller || ![NSThread isMainThread]) return nullptr;
  return [[TexelTouchLayoutHost alloc] initWithRuntime:runtime viewController:view_controller];
}

extern "C" XeniaIOSTouchLayoutUICoordinator* xe_texel_touch_layout_host_coordinator(void* opaque_host) {
  return [(TexelTouchLayoutHost*)opaque_host coordinator];
}

extern "C" void xe_texel_touch_layout_host_set_overlay(void* opaque_host, XeniaTouchControlsOverlayView* overlay) {
  [(TexelTouchLayoutHost*)opaque_host setOverlay:overlay];
}

extern "C" void xe_texel_touch_layout_host_destroy(void* opaque_host) {
  [(TexelTouchLayoutHost*)opaque_host release];
}

extern "C" void xe_texel_touch_layout_host_apply_default(void* opaque_host) {
  [(TexelTouchLayoutHost*)opaque_host applyDefaultLayout];
}
