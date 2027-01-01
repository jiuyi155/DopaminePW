// Layout normalisation for legacy PreferenceLoader panes hosted inside the
// iOS 27 SwiftUI Settings split view.
#import "PL27Fix.h"
#import "PL27Diag.h"
#import <objc/message.h>
#import <objc/runtime.h>
#include <math.h>
#include <string.h>

static BOOL pl27_rects_meaningfully_overlap(CGRect a, CGRect b) {
    if (CGRectIsEmpty(a) || CGRectIsEmpty(b)) return NO;
    CGRect inter = CGRectIntersection(a, b);
    if (CGRectIsNull(inter) || CGRectIsEmpty(inter)) return NO;
    CGFloat interArea = inter.size.width * inter.size.height;
    CGFloat minArea = fmin(a.size.width * a.size.height, b.size.width * b.size.height);
    return minArea > 1.0 && interArea > minArea * 0.25;
}

static void pl27_collect_labels(UIView *view, NSMutableArray<UILabel *> *labels,
                                NSUInteger depth) {
    if (view == nil || depth > 12) return;
    if ([view isKindOfClass:UILabel.class]) [labels addObject:(UILabel *)view];
    for (UIView *subview in view.subviews) {
        pl27_collect_labels(subview, labels, depth + 1);
    }
}

static NSArray<UITableView *> *pl27_find_tables(UIView *view, NSUInteger depth,
                                                NSMutableArray<UITableView *> *out) {
    if (view == nil || depth > 12) return out;
    if ([view isKindOfClass:UITableView.class]) {
        [out addObject:(UITableView *)view];
        return out;
    }
    for (UIView *subview in view.subviews) pl27_find_tables(subview, depth + 1, out);
    return out;
}

static void pl27_log_once_for_key(NSString *key, NSString *message) {
    static NSMutableSet<NSString *> *seen;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        seen = [NSMutableSet set];
    });
    if ([seen containsObject:key]) return;
    [seen addObject:key];
    PL27BridgeLog(@"FIX %@", message);
}

static void pl27_fix_cell(UITableViewCell *cell) {
    if (cell == nil) return;
    UILabel *titleLabel = cell.textLabel;
    UILabel *detailLabel = cell.detailTextLabel;
    NSMutableArray<UILabel *> *labels = [NSMutableArray array];
    pl27_collect_labels(cell, labels, 0);

    // 1. A custom label (e.g. Cylinder's _valueLabel showing the current
    //    selection) overlaps PSTableCell's detailTextLabel placeholder: the
    //    custom value is the intended right-hand text, hide the standard one.
    if (detailLabel != nil && detailLabel.text.length > 0 && !detailLabel.hidden) {
        for (UILabel *label in labels) {
            if (label == detailLabel || label == titleLabel) continue;
            if (label.hidden || label.text.length == 0) continue;
            if (!pl27_rects_meaningfully_overlap(label.frame, detailLabel.frame)) continue;
            detailLabel.hidden = YES;
            pl27_log_once_for_key([@"detail-overlap-" stringByAppendingString:
                                       NSStringFromClass(cell.class)],
                                  [NSString stringWithFormat:
                                       @"hid detailTextLabel overlapping custom label %@ in %@ (detail=\"%@\" custom=\"%@\")",
                                       NSStringFromClass(label.class),
                                       NSStringFromClass(cell.class),
                                       detailLabel.text, label.text]);
            break;
        }
    }

    // 2. Keep custom value labels and long detail text clear of the accessory.
    CGFloat limit = cell.contentView.frame.size.width;
    if (cell.accessoryView != nil) {
        limit = cell.accessoryView.frame.origin.x;
    } else if (cell.accessoryType != UITableViewCellAccessoryNone) {
        for (UIView *subview in cell.subviews) {
            NSString *name = NSStringFromClass(subview.class);
            if ([name containsString:@"Accessory"]) {
                limit = fmin(limit, subview.frame.origin.x);
            }
        }
    }
    if (limit > 1.0) {
        for (UILabel *label in labels) {
            if (label == titleLabel) continue;
            if (label.hidden || label.text.length == 0) continue;
            if (label == detailLabel && !label.hidden) {
                CGFloat overflow = CGRectGetMaxX(label.frame) - (limit - 4.0);
                if (overflow > 2.0) {
                    CGRect frame = label.frame;
                    frame.size.width = fmax(20.0, frame.size.width - overflow);
                    label.frame = frame;
                    if (label.numberOfLines == 1) label.numberOfLines = 0;
                    pl27_log_once_for_key([@"detail-clip-" stringByAppendingString:
                                               NSStringFromClass(cell.class)],
                                          [NSString stringWithFormat:
                                               @"clamped detailTextLabel by %.1f in %@",
                                               overflow, NSStringFromClass(cell.class)]);
                }
                continue;
            }
            CGFloat overflow = CGRectGetMaxX(label.frame) - (limit - 4.0);
            if (overflow > 0.5) {
                CGRect frame = label.frame;
                frame.origin.x -= overflow;
                label.frame = frame;
                pl27_log_once_for_key([@"custom-shift-" stringByAppendingString:
                                           NSStringFromClass(cell.class)],
                                      [NSString stringWithFormat:
                                           @"shifted custom label %@ by %.1f in %@",
                                           NSStringFromClass(label.class), overflow,
                                           NSStringFromClass(cell.class)]);
            }
        }
    }
}

static void pl27_fix_header(UITableView *table) {
    UIView *header = table.tableHeaderView;
    if (header == nil) return;
    static const CGFloat kMaxHeaderHeight = 120.0;
    if (header.frame.size.height <= kMaxHeaderHeight + 0.5) return;
    NSArray<UIView *> *subviews = header.subviews;
    if (subviews.count == 0) return;
    BOOL allImage = YES;
    for (UIView *subview in subviews) {
        if (![subview isKindOfClass:UIImageView.class]) {
            allImage = NO;
            break;
        }
    }
    if (!allImage) return;
    CGRect headerFrame = header.frame;
    headerFrame.size.height = kMaxHeaderHeight;
    header.frame = headerFrame;
    for (UIImageView *imageView in (NSArray<UIImageView *> *)subviews) {
        imageView.frame = header.bounds;
        imageView.contentMode = UIViewContentModeScaleAspectFill;
        imageView.clipsToBounds = YES;
    }
    // Re-install so the table recomputes its content geometry for the new height.
    table.tableHeaderView = header;
    pl27_log_once_for_key([@"header-" stringByAppendingString:NSStringFromClass(table.class)],
                          [NSString stringWithFormat:
                               @"compacted tableHeaderView %@ from %.1f to %.1f",
                               NSStringFromClass(header.class),
                               headerFrame.size.height, kMaxHeaderHeight]);
}

static void pl27_fix_table(UITableView *table, UIViewController *pane) {
    UIView *root = pane.view;
    UIEdgeInsets safe = root.safeAreaInsets;
    CGRect bounds = root.bounds;
    if (safe.left > 0.5 && table.superview == root) {
        CGRect frame = table.frame;
        CGFloat desiredWidth = bounds.size.width - safe.left - safe.right;
        if (fabs(frame.origin.x) < 0.5 && frame.size.width > desiredWidth + 1.0) {
            table.frame = CGRectMake(safe.left, frame.origin.y, desiredWidth,
                                     frame.size.height);
            pl27_log_once_for_key([@"table-frame-" stringByAppendingString:
                                       NSStringFromClass(pane.class)],
                                  [NSString stringWithFormat:
                                       @"inset table in %@: x=%.1f width=%.1f",
                                       NSStringFromClass(pane.class), safe.left,
                                       desiredWidth]);
        }
    }
    pl27_fix_header(table);
    for (UITableViewCell *cell in table.visibleCells) {
        pl27_fix_cell(cell);
    }
}

void PL27FixLayout(UIViewController *pane) {
    if (pane == nil || !pane.isViewLoaded) return;
    NSMutableArray<UITableView *> *tables = [NSMutableArray array];
    pl27_find_tables(pane.view, 0, tables);
    for (UITableView *table in tables) {
        pl27_fix_table(table, pane);
    }
}

static Class pl27_fixed_subclass(Class base) {
    if (base == Nil) return Nil;
    NSString *baseName = NSStringFromClass(base);
    if ([baseName hasPrefix:@"PL27Fixed_"]) return base;
    NSString *name = [@"PL27Fixed_" stringByAppendingString:baseName];
    Class existing = objc_getClass(name.UTF8String);
    if (existing != Nil) return existing;
    Class cls = objc_allocateClassPair(base, name.UTF8String, 0);
    if (cls == Nil) return base;
    Method layout = class_getInstanceMethod(base, @selector(viewDidLayoutSubviews));
    if (layout != NULL) {
        IMP original = method_getImplementation(layout);
        const char *types = method_getTypeEncoding(layout);
        IMP replacement = imp_implementationWithBlock(^(UIViewController *selfObject) {
            ((void (*)(id, SEL))original)(selfObject, @selector(viewDidLayoutSubviews));
            PL27FixLayout(selfObject);
        });
        class_addMethod(cls, @selector(viewDidLayoutSubviews), replacement, types);
    }
    Method appear = class_getInstanceMethod(base, @selector(viewDidAppear:));
    if (appear != NULL) {
        IMP original = method_getImplementation(appear);
        const char *types = method_getTypeEncoding(appear);
        IMP replacement = imp_implementationWithBlock(^(UIViewController *selfObject, BOOL animated) {
            ((void (*)(id, SEL, BOOL))original)(selfObject, @selector(viewDidAppear:), animated);
            PL27FixLayout(selfObject);
        });
        class_addMethod(cls, @selector(viewDidAppear:), replacement, types);
    }
    objc_registerClassPair(cls);
    return cls;
}

void PL27FixPreparePane(UIViewController *pane) {
    if (pane == nil) return;
    Class base = object_getClass(pane);
    Class fixed = pl27_fixed_subclass(base);
    if (fixed != Nil && fixed != base) {
        object_setClass(pane, fixed);
    }
}
