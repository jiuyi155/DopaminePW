// Diagnostic instrumentation for PreferenceLoader27 on iOS 27.0.1.
// Gated behind flag files in /var/jb so a normal run does nothing:
//   /var/jb/.pl27_debug     : enable view dumps + in-process screenshots
//   /var/jb/.pl27_autotest  : title of a tweak entry to open automatically
//   /var/jb/.pl27_autotap   : row label to "tap" inside the opened pane
#import "PL27Diag.h"
#import <objc/message.h>
#import <objc/runtime.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

extern void PL27OpenTweak(NSString *title);

static BOOL diag_flag(const char *path) {
    return access(path, F_OK) == 0;
}

static NSString *diag_read_trim(const char *path) {
    NSData *data = [NSData dataWithContentsOfFile:@(path)];
    if (data == nil) return nil;
    NSString *string = [[NSString alloc] initWithData:data
                                             encoding:NSUTF8StringEncoding];
    return [string
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static UIWindow *diag_key_window(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        for (UIWindow *window in windowScene.windows) {
            if (window.isKeyWindow) return window;
        }
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!window.hidden) return window;
        }
    }
    return nil;
}

static void diag_log_class_images(void) {
    static BOOL done;
    if (done) return;
    done = YES;
    NSArray<NSString *> *names = @[
        @"PSListController", @"PSTableCell", @"PSSpecifier", @"PSViewController",
        @"PSRootController", @"PSLinkCell", @"PSSwitchTableCell",
        @"PSControlTableCell", @"PSLinkListCell", @"PSListItemsController",
        @"PSTextFieldSpecifier", @"PSEditableListController",
        @"PSBasePreferencesController", @"PSListControllerCell",
    ];
    for (NSString *name in names) {
        Class cls = objc_getClass(name.UTF8String);
        if (cls == Nil) {
            PL27BridgeLog(@"DIAG class %@ absent", name);
            continue;
        }
        const char *image = class_getImageName(cls);
        PL27BridgeLog(@"DIAG class %@ image=%s super=%@", name,
                      image ? image : "?", NSStringFromClass(class_getSuperclass(cls)));
    }
    Class tableCell = objc_getClass("PSTableCell");
    if (tableCell != Nil) {
        unsigned int count = 0;
        Method *methods = class_copyMethodList(tableCell, &count);
        NSMutableString *list = [NSMutableString string];
        for (unsigned int i = 0; i < count; ++i) {
            [list appendFormat:@"%s ", sel_getName(method_getName(methods[i]))];
        }
        free(methods);
        PL27BridgeLog(@"DIAG PSTableCell %u methods: %@", count, list);
    }
    Class listController = objc_getClass("PSListController");
    if (listController != Nil) {
        unsigned int count = 0;
        Method *methods = class_copyMethodList(listController, &count);
        NSMutableString *list = [NSMutableString string];
        for (unsigned int i = 0; i < count; ++i) {
            const char *name = sel_getName(method_getName(methods[i]));
            if (strstr(name, "cell") || strstr(name, "Cell") || strstr(name, "spec") ||
                strstr(name, "table") || strstr(name, "Table") || strstr(name, "push") ||
                strstr(name, "Push") || strstr(name, "viewDidLoad") ||
                strstr(name, "viewWill") || strstr(name, "layout")) {
                [list appendFormat:@"%s ", name];
            }
        }
        free(methods);
        PL27BridgeLog(@"DIAG PSListController %u methods, interesting: %@", count, list);
    }
}

static void diag_dump_vc(UIViewController *controller, int depth, NSMutableString *out) {
    if (controller == nil || depth > 10) return;
    [out appendFormat:@"\n%*sVC %@ viewFrame=%@ loaded=%d parent=%@ presenting=%@",
                     depth * 2, "", NSStringFromClass(controller.class),
                     controller.isViewLoaded ? NSStringFromCGRect(controller.view.frame) : @"(not loaded)",
                     controller.isViewLoaded, NSStringFromClass(controller.parentViewController.class),
                     NSStringFromClass(controller.presentingViewController.class)];
    if ([controller isKindOfClass:UINavigationController.class]) {
        UINavigationController *nav = (UINavigationController *)controller;
        NSMutableArray *stack = [NSMutableArray array];
        for (UIViewController *vc in nav.viewControllers) {
            [stack addObject:NSStringFromClass(vc.class)];
        }
        [out appendFormat:@"\n%*s  NAV stack=%@ navBarHidden=%d navBarFrame=%@ interactivePop=%ld top=%@",
                         depth * 2, "", stack, nav.navigationBarHidden,
                         NSStringFromCGRect(nav.navigationBar.frame),
                         (long)nav.interactivePopGestureRecognizer.state,
                         NSStringFromClass(nav.topViewController.class)];
    } else if ([controller isKindOfClass:UISplitViewController.class]) {
        UISplitViewController *split = (UISplitViewController *)controller;
        [out appendFormat:@"\n%*s  SPLIT displayMode=%ld preferred=%ld style=%ld collapsed=%d",
                         depth * 2, "", (long)split.displayMode,
                         (long)split.preferredDisplayMode, (long)split.style,
                         split.collapsed];
    } else if ([controller isKindOfClass:UITabBarController.class]) {
        [out appendFormat:@"\n%*s  TAB selected=%ld",
                         depth * 2, "", (long)((UITabBarController *)controller).selectedIndex];
    }
    for (UIViewController *child in controller.childViewControllers) {
        diag_dump_vc(child, depth + 1, out);
    }
    if (controller.presentedViewController != nil) {
        diag_dump_vc(controller.presentedViewController, depth + 1, out);
    }
}

static void diag_dump_cell_ivars(UITableViewCell *cell, int depth, NSMutableString *out) {
    for (Class cls = [cell class]; cls != Nil && cls != NSObject.class;
         cls = class_getSuperclass(cls)) {
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList(cls, &count);
        for (unsigned int i = 0; i < count; ++i) {
            const char *name = ivar_getName(ivars[i]);
            const char *type = ivar_getTypeEncoding(ivars[i]);
            if (name == NULL || type == NULL || type[0] != '@') continue;
            if (!strstr(name, "abel") && !strstr(name, "ccessory") &&
                !strstr(name, "witch") && !strstr(name, "utton") &&
                !strstr(name, "mSwitch") && !strstr(name, "ontentView")) {
                continue;
            }
            @try {
                id value = object_getIvar(cell, ivars[i]);
                if ([value isKindOfClass:UIView.class]) {
                    UIView *view = (UIView *)value;
                    [out appendFormat:@"\n%*s  ivar %@.%s = %@ frame=%@ hidden=%d",
                                     depth * 2, "", NSStringFromClass(cls), name,
                                     NSStringFromClass(view.class),
                                     NSStringFromCGRect(view.frame), view.hidden];
                    if ([view isKindOfClass:UILabel.class]) {
                        UILabel *label = (UILabel *)view;
                        [out appendFormat:@" text=\"%@\" font=%.1f lines=%ld align=%ld",
                                         label.text, (double)label.font.pointSize,
                                         (long)label.numberOfLines,
                                         (long)label.textAlignment];
                    }
                } else if ([value isKindOfClass:NSString.class]) {
                    [out appendFormat:@"\n%*s  ivar %@.%s = \"%@\"",
                                     depth * 2, "", NSStringFromClass(cls), name, value];
                }
            } @catch (__unused NSException *exception) {
            }
        }
        free(ivars);
    }
}

static void diag_dump_view(UIView *view, int depth, NSMutableString *out,
                           BOOL interestingBranch, UIView *paneView) {
    if (view == nil || depth > 18) return;
    BOOL containsPane = paneView != nil && (view == paneView ||
                                            [paneView isDescendantOfView:view]);
    NSString *className = NSStringFromClass(view.class);
    BOOL swiftUI = [className containsString:@"SwiftUI"] ||
                  [className containsString:@"Hosting"];
    if (interestingBranch || !swiftUI || containsPane) {
        [out appendFormat:@"\n%*s%@ frame=%@ hidden=%d alpha=%.2f ui=%d clips=%d",
                         depth * 2, "", className, NSStringFromCGRect(view.frame),
                         view.hidden, (double)view.alpha, view.userInteractionEnabled,
                         view.clipsToBounds];
        if ([view isKindOfClass:UILabel.class]) {
            UILabel *label = (UILabel *)view;
            [out appendFormat:@" text=\"%@\" font=%.1f lines=%ld align=%ld",
                             label.text, (double)label.font.pointSize,
                             (long)label.numberOfLines, (long)label.textAlignment];
        } else if ([view isKindOfClass:UITableViewCell.class]) {
            UITableViewCell *cell = (UITableViewCell *)view;
            [out appendFormat:@" reuse=%@ sel=%d accessoryType=%ld accessoryView=%@",
                             cell.reuseIdentifier, cell.selected,
                             (long)cell.accessoryType,
                             cell.accessoryView ? NSStringFromClass(cell.accessoryView.class) : @"nil"];
            if (cell.textLabel != nil) {
                [out appendFormat:@" textLabel=%@ text=\"%@\"",
                                 NSStringFromCGRect(cell.textLabel.frame), cell.textLabel.text];
            }
            if (cell.detailTextLabel != nil) {
                [out appendFormat:@" detail=%@ text=\"%@\"",
                                 NSStringFromCGRect(cell.detailTextLabel.frame), cell.detailTextLabel.text];
            }
            if (cell.accessoryView != nil) {
                [out appendFormat:@" accFrame=%@", NSStringFromCGRect(cell.accessoryView.frame)];
            }
            [out appendFormat:@" contentView=%@", NSStringFromCGRect(cell.contentView.frame)];
            diag_dump_cell_ivars(cell, depth + 1, out);
        } else if ([view isKindOfClass:UITableView.class]) {
            UITableView *table = (UITableView *)view;
            [out appendFormat:@" tableStyle=%ld contentInset=%@ adjustedInset=%@ contentOffset=%@ sepInset=%@ layoutMargins=%@ header=%@",
                             (long)table.style, NSStringFromUIEdgeInsets(table.contentInset),
                             NSStringFromUIEdgeInsets(table.adjustedContentInset),
                             NSStringFromCGPoint(table.contentOffset),
                             NSStringFromUIEdgeInsets(table.separatorInset),
                             NSStringFromUIEdgeInsets(table.layoutMargins),
                             table.tableHeaderView ? [NSString stringWithFormat:@"%@ %@",
                                 NSStringFromClass(table.tableHeaderView.class),
                                 NSStringFromCGRect(table.tableHeaderView.frame)] : @"nil"];
        } else if ([view isKindOfClass:UINavigationBar.class]) {
            UINavigationBar *bar = (UINavigationBar *)view;
            [out appendFormat:@" barHidden=%d items=%lu",
                             bar.hidden, (unsigned long)bar.items.count];
        } else if ([view isKindOfClass:UISwitch.class]) {
            [out appendFormat:@" switchOn=%d", ((UISwitch *)view).isOn];
        }
        interestingBranch = YES;
    }
    for (UIView *subview in view.subviews) {
        diag_dump_view(subview, depth + 1, out, interestingBranch, paneView);
    }
}

static void diag_screenshot(NSString *name) {
    if (!diag_flag("/var/jb/.pl27_debug")) return;
    UIWindow *window = diag_key_window();
    if (window == nil) {
        PL27BridgeLog(@"DIAG screenshot %@: no window", name);
        return;
    }
    UIGraphicsBeginImageContextWithOptions(window.bounds.size, NO, 1.0);
    [window drawViewHierarchyInRect:window.bounds afterScreenUpdates:YES];
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    if (image == nil) {
        PL27BridgeLog(@"DIAG screenshot %@: nil image", name);
        return;
    }
    NSData *png = UIImagePNGRepresentation(image);
    NSString *path = [@"/var/mobile/Library/Logs/" stringByAppendingPathComponent:
        [NSString stringWithFormat:@"pl27_shot_%@.png", name]];
    BOOL ok = [png writeToFile:path atomically:YES];
    PL27BridgeLog(@"DIAG screenshot %@ -> %@ bytes=%lu ok=%d", name, path,
                  (unsigned long)png.length, ok);
}

static void diag_dump(NSString *tag, UIViewController *pane,
                      UINavigationController *navigation) {
    UIWindow *window = diag_key_window();
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"DIAG ===== dump %@ window=%@ bounds=%@ root=%@",
                     tag, NSStringFromClass(window.class),
                     window ? NSStringFromCGRect(window.bounds) : @"?",
                     NSStringFromClass(window.rootViewController.class)];
    diag_dump_vc(window.rootViewController, 0, out);
    UIViewController *paneVC = pane;
    if (paneVC == nil && navigation != nil) paneVC = navigation.topViewController;
    UIView *paneView = (paneVC != nil && paneVC.isViewLoaded) ? paneVC.view : nil;
    if (paneView != nil) {
        [out appendFormat:@"\nDIAG pane=%@ frame=%@ windowFrame=%@ safeInsets=%@",
                         NSStringFromClass(paneVC.class),
                         NSStringFromCGRect(paneView.frame),
                         NSStringFromCGRect([paneView convertRect:paneView.bounds toView:nil]),
                         NSStringFromUIEdgeInsets(paneView.safeAreaInsets)];
        UIViewController *parent = paneVC.parentViewController;
        [out appendFormat:@" parent=%@ nav=%@ navBarHidden=%d",
                         NSStringFromClass(parent.class),
                         NSStringFromClass(paneVC.navigationController.class),
                         paneVC.navigationController.navigationBarHidden];
    }
    if (navigation != nil) {
        [out appendFormat:@"\nDIAG nav=%@ navBarHidden=%d navBarFrame=%@ viewFrame=%@ stack=%@",
                         NSStringFromClass(navigation.class),
                         navigation.navigationBarHidden,
                         NSStringFromCGRect(navigation.navigationBar.frame),
                         NSStringFromCGRect(navigation.view.frame),
                         navigation.viewControllers];
    }
    if (window != nil) {
        diag_dump_view(window, 0, out, NO, paneView);
    }
    NSString *line = nil;
    NSArray<NSString *> *lines = [out componentsSeparatedByString:@"\n"];
    for (line in lines) {
        PL27BridgeLog(@"%@", line);
    }
}

static void diag_find_tables(UIView *view, NSMutableArray<UITableView *> *found) {
    if (view == nil) return;
    if ([view isKindOfClass:UITableView.class]) [found addObject:(UITableView *)view];
    for (UIView *subview in view.subviews) diag_find_tables(subview, found);
}

static NSString *diag_cell_text(UITableViewCell *cell) {
    NSMutableString *text = [NSMutableString string];
    if (cell.textLabel.text.length > 0) [text appendString:cell.textLabel.text];
    if (cell.detailTextLabel.text.length > 0) { [text appendString:@" "]; [text appendString:cell.detailTextLabel.text]; }
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:cell];
    while (stack.count > 0) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        if ([view isKindOfClass:UILabel.class] && ((UILabel *)view).text.length > 0) {
            NSString *t = ((UILabel *)view).text;
            if (![text containsString:t]) { [text appendString:@" "]; [text appendString:t]; }
        }
        for (UIView *subview in view.subviews) [stack addObject:subview];
    }
    return text;
}

static void diag_autotap(UIViewController *pane, NSString *target) {
    if (pane == nil || !pane.isViewLoaded) {
        PL27BridgeLog(@"DIAG autotap: pane not loaded");
        return;
    }
    NSMutableArray<UITableView *> *tables = [NSMutableArray array];
    diag_find_tables(pane.view, tables);
    PL27BridgeLog(@"DIAG autotap target=\"%@\" tables=%lu", target,
                  (unsigned long)tables.count);
    for (UITableView *table in tables) {
        for (UITableViewCell *cell in table.visibleCells) {
            NSString *text = diag_cell_text(cell);
            if (![text containsString:target]) continue;
            NSIndexPath *indexPath = [table indexPathForCell:cell];
            PL27BridgeLog(@"DIAG autotap hit cell=%@ indexPath=%@ text=\"%@\"",
                          NSStringFromClass(cell.class), indexPath, text);
            id<UITableViewDelegate> delegate = table.delegate;
            if ([delegate respondsToSelector:@selector(tableView:willSelectRowAtIndexPath:)]) {
                NSIndexPath *will = [delegate tableView:table willSelectRowAtIndexPath:indexPath];
                PL27BridgeLog(@"DIAG autotap willSelect -> %@", will);
            }
            if ([delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)]) {
                [delegate tableView:table didSelectRowAtIndexPath:indexPath];
                PL27BridgeLog(@"DIAG autotap didSelect done");
            }
            return;
        }
    }
    PL27BridgeLog(@"DIAG autotap: no visible row matches \"%@\"", target);
}

// One-shot diagnostic after a pane has been pushed. Guards against the two
// push paths (direct schedule and SwiftUI substitution) firing back to back.
void PL27DiagAfterPane(UIViewController *pane,
                       UINavigationController *navigation,
                       NSString *title) {
    if (!diag_flag("/var/jb/.pl27_debug")) return;
    static __unsafe_unretained UIViewController *lastPane;
    static CFTimeInterval lastAt;
    CFTimeInterval now = CACurrentMediaTime();
    if (pane == lastPane && now - lastAt < 0.5) return;
    lastPane = pane;
    lastAt = now;
    NSString *safe = [[[title stringByReplacingOccurrencesOfString:@"/" withString:@"_"]
        stringByReplacingOccurrencesOfString:@" " withString:@"_"]
        stringByReplacingOccurrencesOfString:@":" withString:@"_"];
    __unsafe_unretained UIViewController *weakPane = pane;
    __unsafe_unretained UINavigationController *weakNav = navigation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        diag_dump([NSString stringWithFormat:@"%@_after1.5s", safe], weakPane, weakNav);
        diag_screenshot([NSString stringWithFormat:@"%@_1", safe]);
        NSString *tapTarget = diag_read_trim("/var/jb/.pl27_autotap");
        if (tapTarget.length == 0) return;
        diag_autotap(weakPane, tapTarget);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            diag_dump([NSString stringWithFormat:@"%@_aftertap", safe], weakPane, weakNav);
            diag_screenshot([NSString stringWithFormat:@"%@_2", safe]);
        });
    });
}

static UILabel *diag_find_label(UIView *view, NSString *text, int depth) {
    if (view == nil || depth > 20) return nil;
    if ([view isKindOfClass:UILabel.class]) {
        UILabel *label = (UILabel *)view;
        if (label.text.length > 0 && [label.text isEqualToString:text]) return label;
    }
    for (UIView *subview in view.subviews) {
        UILabel *found = diag_find_label(subview, text, depth + 1);
        if (found != nil) return found;
    }
    return nil;
}

static void diag_collect_scrollviews(UIView *view, NSMutableArray<UIScrollView *> *out, int depth) {
    if (view == nil || depth > 20) return;
    if ([view isKindOfClass:UIScrollView.class]) [out addObject:(UIScrollView *)view];
    for (UIView *subview in view.subviews) diag_collect_scrollviews(subview, out, depth + 1);
}

static UILabel *diag_find_label_contains(UIView *view, NSString *text, int depth) {
    if (view == nil || depth > 20) return nil;
    if ([view isKindOfClass:UILabel.class]) {
        UILabel *label = (UILabel *)view;
        if (label.text.length > 0 && [label.text containsString:text]) return label;
    }
    for (UIView *subview in view.subviews) {
        UILabel *found = diag_find_label_contains(subview, text, depth + 1);
        if (found != nil) return found;
    }
    return nil;
}

static void diag_select_sidebar(NSString *title) {
    UIWindow *window = diag_key_window();
    // Our injected rows live in the last section of the sidebar list; scroll
    // the sidebar collection view(s) to the bottom so the row is realised.
    NSMutableArray<UIScrollView *> *scrolls = [NSMutableArray array];
    diag_collect_scrollviews(window, scrolls, 0);
    for (UIScrollView *scroll in scrolls) {
        if (scroll.bounds.size.width > 0 && scroll.bounds.size.width < 400 &&
            scroll.contentSize.height > scroll.bounds.size.height + 10) {
            CGPoint bottom = CGPointMake(scroll.contentOffset.x,
                                         scroll.contentSize.height - scroll.bounds.size.height);
            [scroll setContentOffset:bottom animated:NO];
            [scroll layoutIfNeeded];
            PL27BridgeLog(@"DIAG sidebar scrolled %@ to %@ (contentH=%.1f)",
                          NSStringFromClass(scroll.class), NSStringFromCGPoint(bottom),
                          scroll.contentSize.height);
        }
    }
    UILabel *label = diag_find_label(window, title, 0);
    if (label == nil) label = diag_find_label_contains(window, title, 0);
    if (label == nil) {
        PL27BridgeLog(@"DIAG sidebar: label \"%@\" not found", title);
        return;
    }
    NSMutableArray<NSString *> *chain = [NSMutableArray array];
    UIView *view = label;
    UICollectionViewCell *collectionCell = nil;
    UITableViewCell *tableCell = nil;
    for (int i = 0; view != nil && i < 12; ++i) {
        [chain addObject:[NSString stringWithFormat:@"%@ %@",
                          NSStringFromClass(view.class),
                          NSStringFromCGRect([view convertRect:view.bounds toView:nil])]];
        if ([view isKindOfClass:UICollectionViewCell.class]) collectionCell = (UICollectionViewCell *)view;
        if ([view isKindOfClass:UITableViewCell.class]) tableCell = (UITableViewCell *)view;
        view = view.superview;
    }
    PL27BridgeLog(@"DIAG sidebar chain for \"%@\": %@", title, chain);
    if (collectionCell != nil) {
        UIView *parent = collectionCell.superview;
        while (parent != nil && ![parent isKindOfClass:UICollectionView.class]) parent = parent.superview;
        UICollectionView *cv = (UICollectionView *)parent;
        if (cv == nil) {
            PL27BridgeLog(@"DIAG sidebar: no collection view ancestor");
            return;
        }
        NSIndexPath *indexPath = [cv indexPathForCell:collectionCell];
        PL27BridgeLog(@"DIAG sidebar collection=%@ indexPath=%@ delegate=%@ responds=%d",
                      NSStringFromClass(cv.class), indexPath, NSStringFromClass([cv.delegate class]),
                      [cv.delegate respondsToSelector:@selector(collectionView:didSelectItemAtIndexPath:)]);
        id<UICollectionViewDelegate> delegate = cv.delegate;
        if ([delegate respondsToSelector:@selector(collectionView:shouldSelectItemAtIndexPath:)]) {
            BOOL should = [delegate collectionView:cv shouldSelectItemAtIndexPath:indexPath];
            PL27BridgeLog(@"DIAG sidebar shouldSelect=%d", should);
        }
        if ([delegate respondsToSelector:@selector(collectionView:didSelectItemAtIndexPath:)]) {
            [delegate collectionView:cv didSelectItemAtIndexPath:indexPath];
            PL27BridgeLog(@"DIAG sidebar didSelect sent to %@", NSStringFromClass([delegate class]));
        }
        [cv selectItemAtIndexPath:indexPath animated:YES scrollPosition:UICollectionViewScrollPositionNone];
        if (collectionCell != nil) {
            BOOL act = [collectionCell accessibilityActivate];
            PL27BridgeLog(@"DIAG sidebar accessibilityActivate=%d gestures=%lu", act,
                          (unsigned long)collectionCell.gestureRecognizers.count);
        }
        return;
    }
    if (tableCell != nil) {
        UIView *parent = tableCell.superview;
        while (parent != nil && ![parent isKindOfClass:UITableView.class]) parent = parent.superview;
        UITableView *tv = (UITableView *)parent;
        if (tv == nil) {
            PL27BridgeLog(@"DIAG sidebar: no table view ancestor");
            return;
        }
        NSIndexPath *indexPath = [tv indexPathForCell:tableCell];
        PL27BridgeLog(@"DIAG sidebar table=%@ indexPath=%@ delegate=%@ responds=%d",
                      NSStringFromClass(tv.class), indexPath, NSStringFromClass([tv.delegate class]),
                      [tv.delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)]);
        if ([tv.delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)]) {
            [tv.delegate tableView:tv didSelectRowAtIndexPath:indexPath];
            PL27BridgeLog(@"DIAG sidebar didSelect row sent");
        }
        return;
    }
    PL27BridgeLog(@"DIAG sidebar: no cell ancestor found");
}

void PL27DiagPoll(id state) {
    static CFTimeInterval discoveredAt;
    if (discoveredAt == 0) {
        discoveredAt = CACurrentMediaTime();
        diag_log_class_images();
    }
    if (!diag_flag("/var/jb/.pl27_autotest")) return;
    static BOOL opened;
    if (opened) return;
    if (CACurrentMediaTime() - discoveredAt < 2.0) return;
    NSString *title = diag_read_trim("/var/jb/.pl27_autotest");
    if (title.length == 0) return;
    opened = YES;
    if ([title hasPrefix:@"SELECT:"]) {
        NSString *target = [title substringFromIndex:7];
        PL27BridgeLog(@"DIAG autotest selecting sidebar \"%@\"", target);
        diag_select_sidebar(target);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            diag_dump([NSString stringWithFormat:@"SELECT_%@", target], nil, nil);
            diag_screenshot([NSString stringWithFormat:@"SELECT_%@", target]);
        });
        return;
    }
    PL27BridgeLog(@"DIAG autotest opening \"%@\"", title);
    PL27OpenTweak(title);
}
