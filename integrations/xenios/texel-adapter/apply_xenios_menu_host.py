#!/usr/bin/env python3
from pathlib import Path

root = Path("xenios/src/xenia/ui/ios/app")
header_path = root / "ios_in_game_menu_overlay.h"
source_path = root / "ios_in_game_menu_overlay.mm"
private_path = root / "ios_main_view_controller_private.h"

header = header_path.read_text()
old = "@class XeniaIOSDisplayRow;\n@class XeniaViewController;\n"
protocol = """@class XeniaIOSDisplayRow;
@class XeniaLiveInvite;
@class XeniaLiveFriend;

@protocol XeniaIOSInGameMenuHost <NSObject>
- (void)hideInGameMenuOverlay;
- (void)inGameEditControlsTapped;
- (void)inGameAchievementsTapped;
- (void)inGameSettingsTapped;
- (void)inGameLiveLogTapped;
- (void)inGamePauseTapped;
- (void)presentQuickSettings;
- (void)refreshInGameDisplayMenu;
- (void)exitGameTapped:(UIButton*)sender;
- (void)exitGameToDashboard;
- (void)acceptLiveInvite:(XeniaLiveInvite*)invite;
- (void)joinLiveFriend:(XeniaLiveFriend*)peer;
@end
"""
if header.count(old) != 1:
    raise SystemExit("Expected in-game menu host forward declarations exactly once")
header = header.replace(old, protocol, 1)
header = header.replace(
    "- (instancetype)initWithHost:(XeniaViewController*)host;",
    "- (instancetype)initWithHost:(UIViewController<XeniaIOSInGameMenuHost>*)host;",
    1,
)
needle = "- (BOOL)isActionEnabled:(XeniaIOSInGameMenuAction)action;"
if header.count(needle) != 1:
    raise SystemExit("Expected isActionEnabled declaration exactly once")
header = header.replace(
    needle,
    needle + "\n- (void)setActionEnabled:(BOOL)enabled forAction:(XeniaIOSInGameMenuAction)action;\n- (void)setActionHidden:(BOOL)hidden forAction:(XeniaIOSInGameMenuAction)action;",
    1,
)
header_path.write_text(header)

source = source_path.read_text()
source = source.replace(
    "  XeniaViewController* _host;  // Not retained: it owns this view.",
    "  UIViewController<XeniaIOSInGameMenuHost>* _host;  // Not retained: the Texel host owns this view.",
    1,
)
source = source.replace(
    "- (instancetype)initWithHost:(XeniaViewController*)host {",
    "- (instancetype)initWithHost:(UIViewController<XeniaIOSInGameMenuHost>*)host {",
    1,
)
needle = """- (BOOL)isActionEnabled:(XeniaIOSInGameMenuAction)action {
  UIButton* button = [self buttonForAction:action];
  return button && button.enabled && !button.hidden;
}
"""
if source.count(needle) != 1:
    raise SystemExit("Expected isActionEnabled implementation exactly once")
source = source.replace(
    needle,
    needle + """
- (void)setActionEnabled:(BOOL)enabled forAction:(XeniaIOSInGameMenuAction)action {
  UIButton* button = [self buttonForAction:action];
  if (button) button.enabled = enabled;
}

- (void)setActionHidden:(BOOL)hidden forAction:(XeniaIOSInGameMenuAction)action {
  UIButton* button = [self buttonForAction:action];
  if (button) {
    button.hidden = hidden;
    [self setNeedsLayout];
    [self layoutIfNeeded];
  }
}
""",
    1,
)
source_path.write_text(source)

private = private_path.read_text()
old = "@interface XeniaViewController () <XeniaIOSTouchLayoutUICoordinatorHost,"
new = "@interface XeniaViewController () <XeniaIOSInGameMenuHost,\n                                   XeniaIOSTouchLayoutUICoordinatorHost,"
if private.count(old) != 1:
    raise SystemExit("Expected XeniaViewController protocol list exactly once")
private_path.write_text(private.replace(old, new, 1))
print("Adapted the native XeniOS in-game menu to a host protocol for Texel.")
