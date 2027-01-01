#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

void PL27BridgeLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);

// Diagnostic helpers, only active when /var/jb/.pl27_debug / .pl27_autotest /
// .pl27_autotap flag files exist. No-ops otherwise.
void PL27DiagPoll(id state);
void PL27DiagAfterPane(UIViewController *pane,
                       UINavigationController *navigation,
                       NSString *title);
