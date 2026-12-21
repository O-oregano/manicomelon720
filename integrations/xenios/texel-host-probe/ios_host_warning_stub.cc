// Headless link-probe implementation only. The production Texel adapter must
// route this warning to Texel's own notification UI before shipping.
#include "xenia/ui/ios/shared/ios_host_warning.h"

void xe_ios_show_host_warning(const std::string& message) {
  (void)message;
}
