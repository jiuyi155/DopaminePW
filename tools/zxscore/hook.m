#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>

static BOOL gSwizzling = NO;

static void zx_log(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void zx_log(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *body = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    @synchronized ([NSBundle class]) {
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"zxscore.log"];
        FILE *f = fopen(path.UTF8String, "a");
        if (f) {
            fseek(f, 0, SEEK_END);
            long sz = ftell(f);
            if (sz > 2 * 1024 * 1024) { fclose(f); f = fopen(path.UTF8String, "w"); }
            if (f) { fprintf(f, "%s\n", body.UTF8String); fclose(f); }
        }
    }
}
static NSString *zx_chain(UIView *v) {
    NSMutableArray *a = [NSMutableArray array];
    int d = 0;
    for (UIView *c = v; c != nil && d < 6; c = c.superview, d++) [a addObject:NSStringFromClass(c.class)];
    return [a componentsJoinedByString:@"<"];
}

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
    if ([t isEqualToString:@"优秀"] || [t isEqualToString:@"A+"] || [t isEqualToString:@"A"]) return s;
    if (t.length <= 3) {
        unichar c0 = [t characterAtIndex:0];
        if ((c0 == 'A' || c0 == 'B' || c0 == 'C' || c0 == 'D' || c0 == 'E' || c0 == 'a' || c0 == 'b' || c0 == 'c' || c0 == 'd' || c0 == 'e') && t.length <= 2) return @"A+";
    }
    if ([@[@"良好",@"中等",@"及格",@"不及格",@"待提高",@"待及格",@"较差",@"差",@"优",@"良",@"中",@"合格",@"不合格"] containsObject:t]) return @"优秀";
    return s;
}

static BOOL zx_name_is_score(NSString *name) {
    NSString *cn = name.lowercaseString;
    return [cn containsString:@"score"] || [cn containsString:@"exam"] ||
           [cn containsString:@"result"] || [cn containsString:@"report"] ||
           [cn containsString:@"grade"] || [cn containsString:@"chengji"];
}
static BOOL zx_score_context(UIView *v) {
    int depth = 0;
    for (UIView *cur = v; cur != nil && depth < 12; cur = cur.superview, depth++) {
        if (zx_name_is_score(NSStringFromClass(cur.class))) return YES;
    }
    UIResponder *r = v.nextResponder;
    depth = 0;
    while (r != nil && depth < 12) {
        if ([r isKindOfClass:UIViewController.class] && zx_name_is_score(NSStringFromClass(r.class))) return YES;
        r = r.nextResponder; depth++;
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
    Method m = class_getInstanceMethod(cls, sel);
    if (m == NULL) return;
    const char *types = method_getTypeEncoding(m);
    if (types == NULL) return;
    NSUInteger argc = method_getNumberOfArguments(m);
    char retType[8] = {0};
    method_getReturnType(m, retType, sizeof(retType));
    IMP rep = NULL;
    if (argc == 3) {
        char argType[16] = {0};
        method_getArgumentType(m, 2, argType, sizeof(argType));
        if (argType[0] != '@') return; // only object arguments, never raw pointers/structs
        if (retType[0] != 'v' && retType[0] != '@') return;
        BOOL returnsObject = (retType[0] == '@');
        rep = imp_implementationWithBlock(^(id selfObj, id arg) {
            id newArg = arg;
            @try { newArg = zx_adjust_arg(arg); } @catch (__unused NSException *e) {}
            if (returnsObject) {
                return ((id (*)(id, SEL, id))orig)(selfObj, sel, newArg);
            }
            ((void (*)(id, SEL, id))orig)(selfObj, sel, newArg);
            return (id)nil;
        });
    }
    if (rep != NULL) method_setImplementation(m, rep);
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
        const char *image = class_getImageName(cls);
        if (image == NULL || strstr(image, "zhixue") == NULL) continue;
        unsigned int mcount = 0;
        Method *methods = class_copyMethodList(cls, &mcount);
        for (unsigned int j = 0; j < mcount; j++) {
            const char *name = sel_getName(method_getName(methods[j]));
            if (strncmp(name, "set", 3) != 0 && strncmp(name, "add", 3) != 0) continue;
            NSString *low = [NSString stringWithUTF8String:name].lowercaseString;
            if (![low containsString:@"score"]) continue;
            {
                static NSMutableSet *logged;
                if (!logged) logged = [NSMutableSet set];
                NSString *key = [NSString stringWithFormat:@"%@-%s", NSStringFromClass(cls), name];
                if (![logged containsObject:key] && logged.count < 300) {
                    [logged addObject:key];
                    zx_log(@"SCOREMETHOD %@ %s type=%s", NSStringFromClass(cls), name,
                           method_getTypeEncoding(methods[j]) ?: "?");
                }
            }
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
            if (text.length > 0 && text.length <= 24 &&
                [text rangeOfCharacterFromSet:[NSCharacterSet decimalDigitCharacterSet]].location != NSNotFound) {
                static int labelLogs = 0;
                if (labelLogs < 4000) { labelLogs++; zx_log(@"LABEL \"%@\" chain=%@", text, zx_chain(selfLabel)); }
            }
            if ([selfLabel isKindOfClass:UILabel.class] && zx_score_context(selfLabel)) {
                t = zx_fake_text(text);
            }
            ((void (*)(id, SEL, id))origSetText)(selfLabel, @selector(setText:), t);
        });
        method_setImplementation(setText, rep);
    }
    {
        static BOOL dumped; if (!dumped) { dumped = YES;
        int cn = objc_getClassList(NULL, 0);
        Class *cs = (Class *)malloc(sizeof(Class) * (size_t)cn);
        cn = objc_getClassList(cs, cn);
        for (int i = 0; i < cn; i++) {
            const char *img = class_getImageName(cs[i]);
            if (img == NULL || strstr(img, "zhixue") == NULL) continue;
            NSString *name = NSStringFromClass(cs[i]);
            if (name.lowercaseString.length > 0 &&
                ([name.lowercaseString containsString:@"score"] || [name.lowercaseString containsString:@"exam"] ||
                 [name.lowercaseString containsString:@"report"] || [name.lowercaseString containsString:@"result"])) {
                zx_log(@"SCORECLASS %@", name);
            }
        }
        free(cs);
        }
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

static NSString *const kZXFakeJS = @"(function(){"
@"var applied=0;"
@"function fakeNode(n){"
@"  if(!n||n.nodeType!==3)return;"
@"  var t=n.nodeValue;if(!t)return;"
@"  var g=t.replace(/^\\s+|\\s+$/g,'');"
@"  if(!g)return;"
@"  var m=t.match(/^(\\s*)(\\d{1,3}(?:\\.\\d{1,2})?)(\\s*分?)(\\s*)$/);"
@"  if(m){var v=parseFloat(m[2]);if(v>=0&&v<=150){n.nodeValue=m[1]+'999999'+(m[3]||'');applied++;return;}}"
@"  var g2=g.replace(/\\s/g,'');"
@"  if(/^[A-Ea-e][+-]?等?$/.test(g2) && g2!=='A+' && g2!=='a+'){n.nodeValue=t.replace(g,'A+');applied++;return;}"
@"  if(/^(优秀|良好|中等|及格|不及格|待提高|待及格|较差|差|优|良|中|合格|不合格)$/.test(g2) && g2!=='优秀'){n.nodeValue=t.replace(g,'优秀');applied++;return;}"
@"  var gm=t.match(/^(.*(?:等级|评级|Level|level)\\s*[：:]?\\s*)([A-Ea-e][+-]?等?|优秀|良好|中等|及格|不及格|待提高|待及格|较差|差)\\s*$/);"
@"  if(gm){var tok=/^[A-Ea-e]/.test(gm[2])?'A+':'优秀';n.nodeValue=gm[1]+tok;applied++;return;}"
@"}"
@"function walk(root){"
@"  if(!root)return;"
@"  var w=document.createTreeWalker(root,NodeFilter.SHOW_TEXT,null,false);"
@"  var n;while((n=w.nextNode()))fakeNode(n);"
@"}"
@"function start(){"
@"  if(!document.body)return;"
@"  walk(document.body);"
@"  var obs=new MutationObserver(function(ms){"
@"    for(var i=0;i<ms.length;i++){var m=ms[i];"
@"      if(m.type==='characterData')fakeNode(m.target);"
@"      else{for(var j=0;j<m.addedNodes.length;j++){var a=m.addedNodes[j];if(a.nodeType===3)fakeNode(a);else walk(a);}}}"
@"  });"
@"  obs.observe(document.body,{subtree:true,childList:true,characterData:true});"
@"  setInterval(function(){walk(document.body);},800);"
@"}"
@"if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',start);else start();"
@"})();";

static void zx_install_webview_js(void) {
    static BOOL done; if (done) return; done = YES;
    Class wvCls = NSClassFromString(@"WKWebView");
    if (!wvCls) return;
    SEL initSel = NSSelectorFromString(@"initWithFrame:configuration:");
    Method initM = class_getInstanceMethod(wvCls, initSel);
    if (initM) {
        IMP orig = method_getImplementation(initM);
        IMP rep = imp_implementationWithBlock(^(WKWebView *selfWV, CGRect frame, WKWebViewConfiguration *config) {
            @try {
                if ([config isKindOfClass:WKWebViewConfiguration.class]) {
                    WKUserContentController *ucc = config.userContentController;
                    if (!ucc) { ucc = [[WKUserContentController alloc] init]; config.userContentController = ucc; }
                    WKUserScript *script = [[WKUserScript alloc] initWithSource:kZXFakeJS injectionTime:WKUserScriptInjectionTimeAtDocumentEnd forMainFrameOnly:NO];
                    [ucc addUserScript:script];
                }
            } @catch (__unused NSException *e) {}
            return ((id (*)(id, SEL, CGRect, id))orig)(selfWV, initSel, frame, config);
        });
        method_setImplementation(initM, rep);
    }
}

static void zx_install_vc_web_hooks(void) {
    static BOOL done; if (done) return; done = YES;
    // UIViewController viewDidAppear logging for zhixue VCs
    Class vcCls = [UIViewController class];
    Method vda = class_getInstanceMethod(vcCls, @selector(viewDidAppear:));
    if (vda) {
        IMP orig = method_getImplementation(vda);
        IMP rep = imp_implementationWithBlock(^(UIViewController *selfVC, BOOL animated) {
            @try {
                const char *img = class_getImageName(object_getClass(selfVC));
                if (img && strstr(img, "zhixue")) {
                    zx_log(@"VC %@ title=%@", NSStringFromClass(object_getClass(selfVC)), selfVC.title ?: @"");
                }
            } @catch (__unused NSException *e) {}
            ((void (*)(id, SEL, BOOL))orig)(selfVC, @selector(viewDidAppear:), animated);
        });
        method_setImplementation(vda, rep);
    }
    Class wvCls = NSClassFromString(@"WKWebView");
    if (wvCls) {
        Method lr = class_getInstanceMethod(wvCls, @selector(loadRequest:));
        if (lr) {
            IMP orig = method_getImplementation(lr);
            IMP rep = imp_implementationWithBlock(^(id selfWV, NSURLRequest *req) {
                @try { zx_log(@"WEBVIEW loadRequest %@", req.URL.absoluteString ?: @"?"); } @catch (__unused NSException *e) {}
                ((void (*)(id, SEL, id))orig)(selfWV, @selector(loadRequest:), req);
            });
            method_setImplementation(lr, rep);
        }
    }
}

__attribute__((constructor)) static void zx_init(void) {
    @autoreleasepool {
        zx_swizzle_all();
        zx_install_vc_web_hooks();
        zx_install_webview_js();
    }
}
