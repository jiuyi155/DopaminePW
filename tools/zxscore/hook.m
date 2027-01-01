#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static BOOL gSwizzling = NO;

static NSString *zx_fake_text(NSString *s) {
    if (![s isKindOfClass:NSString.class] || s.length == 0) return s;
    NSString *t = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (t.length == 0 || t.length > 8) return s;
    BOOL fen = [t hasSuffix:@"分"];
    NSString *num = fen ? [t substringToIndex:t.length - 1] : t;
    if (num.length == 0 || num.length > 6) return s;
    NSScanner *sc = [NSScanner scannerWithString:num];
    double d = 0;
    if ([sc scanDouble:&d] && sc.isAtEnd && d >= 0 && d <= 150) {
        return fen ? @"999999分" : @"999999";
    }
    return s;
}

static BOOL zx_score_context(UIView *v) {
    int depth = 0;
    for (UIView *cur = v; cur != nil && depth < 12; cur = cur.superview, depth++) {
        NSString *cn = NSStringFromClass(cur.class).lowercaseString;
        if ([cn containsString:@"score"] || [cn containsString:@"exam"] ||
            [cn containsString:@"result"] || [cn containsString:@"report"] ||
            [cn containsString:@"grade"]) return YES;
    }
    return NO;
}

static void zx_recursive_fake(UIView *v, int depth) {
    if (v == nil || depth > 6) return;
    if ([v isKindOfClass:UILabel.class]) {
        UILabel *l = (UILabel *)v;
        NSString *t = zx_fake_text(l.text);
        if (![t isEqualToString:l.text ?: @""]) l.text = t;
    }
    for (UIView *sub in v.subviews) zx_recursive_fake(sub, depth + 1);
}

static id zx_adjust_arg(id arg) {
    if ([arg isKindOfClass:NSString.class]) return zx_fake_text((NSString *)arg);
    if ([arg isKindOfClass:NSNumber.class]) return @999999;
    if ([arg isKindOfClass:UIView.class]) { zx_recursive_fake((UIView *)arg, 0); }
    return arg;
}

static void zx_swizzle_selector(Class cls, SEL sel, IMP orig) {
    const char *types = method_getTypeEncoding(class_getInstanceMethod(cls, sel));
    if (types == NULL) return;
    NSUInteger argc = method_getNumberOfArguments(class_getInstanceMethod(cls, sel));
    IMP rep = NULL;
    if (argc == 3) {
        rep = imp_implementationWithBlock(^(id selfObj, id arg) {
            id newArg = zx_adjust_arg(arg);
            return ((id (*)(id, SEL, id))orig)(selfObj, sel, newArg);
        });
    } else if (argc == 2) {
        rep = imp_implementationWithBlock(^(id selfObj) {
            return ((id (*)(id, SEL))orig)(selfObj, sel);
        });
    }
    if (rep != NULL) method_setImplementation(class_getInstanceMethod(cls, sel), rep);
}

static void zx_swizzle_all(void) {
    if (gSwizzling) return;
    gSwizzling = YES;
    // 1. Hook score-related property setters on every class.
    int n = objc_getClassList(NULL, 0);
    Class *classes = (Class *)malloc(sizeof(Class) * (size_t)n);
    n = objc_getClassList(classes, n);
    for (int i = 0; i < n; i++) {
        Class cls = classes[i];
        unsigned int mcount = 0;
        Method *methods = class_copyMethodList(cls, &mcount);
        for (unsigned int j = 0; j < mcount; j++) {
            const char *name = sel_getName(method_getName(methods[j]));
            if (strncmp(name, "set", 3) != 0 && strncmp(name, "add", 3) != 0) continue;
            NSString *low = [NSString stringWithUTF8String:name].lowercaseString;
            if (![low containsString:@"score"]) continue;
            zx_swizzle_selector(cls, method_getName(methods[j]), method_getImplementation(methods[j]));
        }
        free(methods);
    }
    free(classes);

    // 2. Hook -[UILabel setText:] only inside score/exam/report views.
    Class labelCls = [UILabel class];
    Method setText = class_getInstanceMethod(labelCls, @selector(setText:));
    if (setText != NULL) {
        IMP origSetText = method_getImplementation(setText);
        IMP rep = imp_implementationWithBlock(^(UILabel *selfLabel, NSString *text) {
            NSString *t = text;
            if ([selfLabel isKindOfClass:UILabel.class] && zx_score_context(selfLabel)) {
                t = zx_fake_text(text);
            }
            ((void (*)(id, SEL, id))origSetText)(selfLabel, @selector(setText:), t);
        });
        method_setImplementation(setText, rep);
    }
    Method setAttr = class_getInstanceMethod(labelCls, @selector(setAttributedText:));
    if (setAttr != NULL) {
        IMP origSetAttr = method_getImplementation(setAttr);
        IMP rep = imp_implementationWithBlock(^(UILabel *selfLabel, NSAttributedString *attr) {
            NSAttributedString *a = attr;
            if ([selfLabel isKindOfClass:UILabel.class] && zx_score_context(selfLabel) &&
                [attr isKindOfClass:NSAttributedString.class] && attr.length > 0) {
                NSString *t = zx_fake_text(attr.string);
                if (![t isEqualToString:attr.string]) a = [[NSAttributedString alloc] initWithString:t attributes:[attr attributesAtIndex:0 effectiveRange:NULL]];
            }
            ((void (*)(id, SEL, id))origSetAttr)(selfLabel, @selector(setAttributedText:), a);
        });
        method_setImplementation(setAttr, rep);
    }
}

__attribute__((constructor)) static void zx_init(void) {
    @autoreleasepool {
        zx_swizzle_all();
    }
}
