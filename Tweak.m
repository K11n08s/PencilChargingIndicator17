// PencilChargingIndicator17
// Apple Pencil style charging indicator for iOS 15 - 17 (rootless).
// An independent rewrite inspired by PencilChargingIndicator by shiftcmdk (2019).
//
// Linux iOS toolchains emit the pre-iOS 14 arm64e ABI for a few Objective-C constructs.
// To stay valid under the current arm64e ABI this file must NOT use:
//   @implementation, blocks (^), @"literals"/CFSTR, @try/@catch, C++.
// Classes are created at runtime and strings are built with S().
// scripts/package.py refuses to package a binary that breaks these rules.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>

#define S(x) ([NSString stringWithUTF8String:(x)])
#define PREFS "io.github.pencilchargingindicator17"

enum { STYLE_LIGHT, STYLE_DARK, STYLE_LIGHT_BLUR, STYLE_DARK_BLUR, STYLE_AUTO, STYLE_AUTO_BLUR };
enum { KIND_CHARGING, KIND_LOW, KIND_PREVIEW };

static id gCtl;               // instance of the runtime class PCI17Controller
static UIWindow *gWindow;
static UIView *gHolder, *gPill;
static BOOL gInited, gExternal;
static int gPercent = -1;
static CFTimeInterval gLastShow = -100, gLastLow = -100;

#pragma mark - Preferences

static id pref(const char *key) {
    return CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)S(key), (__bridge CFStringRef)S(PREFS)));
}
static BOOL prefBool(const char *key, BOOL def) {
    id v = pref(key);
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : def;
}
static NSInteger prefInt(const char *key, NSInteger def) {
    id v = pref(key);
    return [v respondsToSelector:@selector(integerValue)] ? [v integerValue] : def;
}

#pragma mark - Battery (IOKit power sources; no private SpringBoard API needed)

static CFTypeRef (*pCopyInfo)(void);
static CFArrayRef (*pCopyList)(CFTypeRef);
static CFDictionaryRef (*pGetDesc)(CFTypeRef, CFTypeRef);
static CFRunLoopSourceRef (*pCreateSource)(void (*)(void *), void *);

static BOOL readBattery(int *percent, BOOL *external) {
    if (!pCopyInfo || !pCopyList || !pGetDesc) return NO;
    CFTypeRef info = pCopyInfo();
    if (!info) return NO;
    CFArrayRef list = pCopyList(info);
    BOOL ok = NO;
    for (CFIndex i = 0; list && i < CFArrayGetCount(list) && !ok; i++) {
        NSDictionary *d = (__bridge NSDictionary *)pGetDesc(info, CFArrayGetValueAtIndex(list, i));
        // Skip accessories (AirPods, MagSafe battery...): only the internal battery counts.
        if (![[d objectForKey:S("Type")] isEqual:S("InternalBattery")]) continue;
        NSNumber *cur = [d objectForKey:S("Current Capacity")], *max = [d objectForKey:S("Max Capacity")];
        if (!cur) continue;
        double m = max ? [max doubleValue] : 100;
        int p = (int)lround([cur doubleValue] * 100.0 / (m > 0 ? m : 100));
        *percent = p < 0 ? 0 : (p > 100 ? 100 : p);
        *external = [[d objectForKey:S("Power Source State")] isEqual:S("AC Power")];
        ok = YES;
    }
    if (list) CFRelease(list);
    CFRelease(info);
    return ok;
}

#pragma mark - SpringBoard state (every private call is guarded)

static id sharedIfExists(const char *cls) {
    Class c = objc_getClass(cls);
    SEL s = sel_registerName("sharedInstanceIfExists");
    if (!c || ![c respondsToSelector:s]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(c, s);
}
static BOOL isLocked(void) {
    id m = sharedIfExists("SBLockScreenManager");
    SEL s = sel_registerName("isUILocked");
    return [m respondsToSelector:s] && ((BOOL (*)(id, SEL))objc_msgSend)(m, s);
}
static BOOL placeAllowed(void) {
    if (isLocked()) return prefBool("lockscreen", YES);
    UIApplication *app = [UIApplication sharedApplication];
    SEL s = sel_registerName("_accessibilityFrontMostApplication");
    if (![app respondsToSelector:s]) return YES;
    BOOL inApp = ((id (*)(id, SEL))objc_msgSend)(app, s) != nil;
    return inApp ? prefBool("apps", YES) : prefBool("homescreen", YES);
}
static NSInteger orientation(void) {
    if (!prefBool("rotation", YES) || isLocked()) return 1;
    UIApplication *app = [UIApplication sharedApplication];
    SEL s = sel_registerName("activeInterfaceOrientation");
    if (![app respondsToSelector:s]) return 1;
    NSInteger o = ((NSInteger (*)(id, SEL))objc_msgSend)(app, s);
    return (o >= 1 && o <= 4) ? o : 1;
}

#pragma mark - Window

static BOOL retYES(id self, SEL _cmd) { return YES; }
static UIView *hitNil(id self, SEL _cmd, CGPoint p, UIEvent *e) { return nil; }

static UIWindowScene *mainScene(void) {
    UIWindowScene *fallback = nil;
    Class sb = objc_getClass("SBWindowScene");
    NSArray *all = [[[UIApplication sharedApplication] connectedScenes] allObjects];
    for (NSUInteger i = 0; i < [all count]; i++) {
        UIWindowScene *sc = [all objectAtIndex:i];
        if (![sc isKindOfClass:[UIWindowScene class]] || [sc screen] != [UIScreen mainScreen]) continue;
        if (sb && [sc isMemberOfClass:sb]) return sc;
        // The Dynamic Island lives in its own scene; never attach to that one.
        if (strstr(object_getClassName(sc), "SystemAperture")) continue;
        if (!fallback) fallback = sc;
    }
    return fallback;
}

static UIWindow *makeWindow(UIWindowScene *scene) {
    static Class cls;
    if (!cls) {
        cls = objc_allocateClassPair([UIWindow class], "PCI17SecureWindow", 0);
        if (!cls) return nil;
        class_addMethod(cls, sel_registerName("_shouldCreateContextAsSecure"), (IMP)retYES, "B@:");
        class_addMethod(cls, sel_registerName("_ignoresHitTest"), (IMP)retYES, "B@:");
        class_addMethod(cls, @selector(hitTest:withEvent:), (IMP)hitNil, "@@:{CGPoint=dd}@");
        objc_registerClassPair(cls);
    }
    UIWindow *w = [(UIWindow *)[cls alloc] initWithWindowScene:scene];
    [w setFrame:[[scene screen] bounds]];
    [w setWindowLevel:100000];
    [w setBackgroundColor:[UIColor clearColor]];
    [w setUserInteractionEnabled:NO];
    return w;
}

#pragma mark - Drawing helpers

// Bolt polygon centred on (12, 5.75), scaled around its centre.
static void addBolt(UIBezierPath *p, CGFloat k) {
    static const CGFloat pt[6][2] = { {1.6, -6.2}, {-3.6, 0.9}, {-0.4, 0.9}, {-1.6, 6.2}, {3.6, -0.9}, {0.4, -0.9} };
    for (int i = 0; i < 6; i++) {
        CGPoint q = CGPointMake(12 + pt[i][0] * k, 5.75 + pt[i][1] * k);
        if (i) [p addLineToPoint:q]; else [p moveToPoint:q];
    }
    [p closePath];
}

static UIView *batteryView(int percent, BOOL dark, BOOL bolt) {
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 26.5, 11.5)];
    UIColor *line = [UIColor colorWithWhite:dark ? 1 : 0.3 alpha:1];
    UIColor *color = percent < 20 || !bolt ? [UIColor systemRedColor] : [UIColor systemGreenColor];
    if (bolt && [[NSProcessInfo processInfo] isLowPowerModeEnabled]) color = [UIColor systemYellowColor];

    CALayer *shell = [CALayer layer], *body = [CALayer layer], *fill = [CALayer layer], *pin = [CALayer layer];
    [shell setFrame:[v bounds]];
    [body setFrame:CGRectMake(0, 0, 24, 11.5)];
    [body setCornerRadius:3.5];
    [body setBorderWidth:1];
    [body setBorderColor:[line CGColor]];
    [fill setFrame:CGRectMake(2, 2, fmax(1.5, 20.0 * percent / 100.0), 7.5)];
    [fill setCornerRadius:percent < 10 ? 0.75 : 1.75];
    [fill setBackgroundColor:[color CGColor]];
    [pin setFrame:CGRectMake(25, 4, 1.5, 3.5)];
    [pin setCornerRadius:0.75];
    [pin setBackgroundColor:[line CGColor]];
    [shell addSublayer:body];
    [shell addSublayer:fill];
    [shell addSublayer:pin];
    [[v layer] addSublayer:shell];

    if (bolt) {
        // Cut a slightly larger bolt out of the battery so the real one has a clean gap around it.
        UIBezierPath *hole = [UIBezierPath bezierPathWithRect:CGRectMake(-2, -2, 31, 16)];
        addBolt(hole, 1.45);
        CAShapeLayer *mask = [CAShapeLayer layer];
        [mask setPath:[hole CGPath]];
        [mask setFillRule:kCAFillRuleEvenOdd];
        [shell setMask:mask];
        UIBezierPath *path = [UIBezierPath bezierPath];
        addBolt(path, 1);
        CAShapeLayer *b = [CAShapeLayer layer];
        [b setPath:[path CGPath]];
        [b setFillColor:[[UIColor colorWithWhite:dark ? 1 : 0 alpha:1] CGColor]];
        [[v layer] addSublayer:b];
    }
    return v;
}

static UILabel *label(NSString *text, CGFloat size, UIColor *color) {
    UILabel *l = [[UILabel alloc] init];
    [l setText:text];
    [l setFont:[UIFont systemFontOfSize:size weight:UIFontWeightSemibold]];
    [l setTextColor:color];
    [l setTextAlignment:NSTextAlignmentCenter];
    [l sizeToFit];
    return l;
}

static NSNumber *num(double d) { return [NSNumber numberWithDouble:d]; }

static void animate(CALayer *layer, const char *keyPath, double from, double to, double delay, double dur, BOOL spring) {
    CABasicAnimation *a;
    if (spring) {
        CASpringAnimation *sp = [CASpringAnimation animationWithKeyPath:S(keyPath)];
        [sp setMass:1]; [sp setStiffness:220]; [sp setDamping:24];
        a = sp;
    } else {
        a = [CABasicAnimation animationWithKeyPath:S(keyPath)];
        [a setTimingFunction:[CAMediaTimingFunction functionWithControlPoints:0.25 :0.1 :0.25 :1]];
    }
    [a setFromValue:num(from)];
    [a setToValue:num(to)];
    [a setDuration:dur];
    [a setBeginTime:[layer convertTime:CACurrentMediaTime() fromLayer:nil] + delay];
    [a setFillMode:kCAFillModeBoth];
    [a setRemovedOnCompletion:NO];
    [layer addAnimation:a forKey:S(keyPath)];
}

#pragma mark - Show / hide

static void cancelTimers(void) {
    [NSObject cancelPreviousPerformRequestsWithTarget:gCtl];
}
static void teardown(void) {
    [gHolder removeFromSuperview];
    gHolder = nil; gPill = nil;
    [gWindow setHidden:YES];
    gWindow = nil;
}

static BOOL show(int kind, int percent) {
    if (kind != KIND_PREVIEW && !placeAllowed()) return NO;
    UIWindowScene *scene = mainScene();
    if (!scene) return NO;

    cancelTimers();
    teardown();
    gWindow = makeWindow(scene);
    if (!gWindow) return NO;

    // Appearance
    NSInteger style = prefInt("style", STYLE_AUTO_BLUR);
    BOOL blur = style == STYLE_LIGHT_BLUR || style == STYLE_DARK_BLUR || style == STYLE_AUTO_BLUR;
    BOOL dark = style == STYLE_DARK || style == STYLE_DARK_BLUR;
    if (style == STYLE_AUTO || style == STYLE_AUTO_BLUR)
        dark = [[[UIScreen mainScreen] traitCollection] userInterfaceStyle] == UIUserInterfaceStyleDark;
    BOOL fast = prefBool("fasteranimations", NO);
    BOOL low = kind == KIND_LOW;

    // Contents
    NSString *msg = low ? nil : pref("chargingmessage");
    if (![msg isKindOfClass:[NSString class]] || ![msg length])
        msg = low ? S("Low Battery") : [[UIDevice currentDevice] name];
    UIColor *textColor = [UIColor colorWithWhite:dark ? 1 : 0 alpha:1];
    UILabel *name = label(msg, 14, textColor);
    UILabel *pct = label([[num(percent) stringValue] stringByAppendingString:S("%")], 11,
                         low ? [UIColor systemRedColor] : [UIColor colorWithWhite:dark ? 1 : 0 alpha:0.6]);
    UIView *bat = batteryView(percent, dark, !low);

    // Holder that follows the interface orientation
    CGRect wb = [gWindow bounds];
    NSInteger o = orientation();
    BOOL landscape = (o == 3 || o == 4) && wb.size.width < wb.size.height;
    CGFloat W = landscape ? wb.size.height : wb.size.width;
    CGFloat H = landscape ? wb.size.width : wb.size.height;
    gHolder = [[UIView alloc] initWithFrame:CGRectMake(0, 0, W, H)];
    [gHolder setCenter:CGPointMake(wb.size.width / 2, wb.size.height / 2)];
    // 3 = UIInterfaceOrientationLandscapeRight, 4 = LandscapeLeft, 2 = upside down
    CGFloat angle = landscape ? (o == 3 ? M_PI_2 : -M_PI_2) : (o == 2 ? M_PI : 0);
    [gHolder setTransform:CGAffineTransformMakeRotation(angle)];

    // Pill, right below the Dynamic Island / notch in portrait
    CGFloat h = 50, w = fmin(fmax([name bounds].size.width + 64, 190), fmin(W - 40, 320));
    CGFloat inset = [gWindow safeAreaInsets].top;
    CGFloat top = landscape ? 10 : (inset > 20 ? inset + 4 : 24);
    gPill = [[UIView alloc] initWithFrame:CGRectMake((W - w) / 2, top, w, h)];
    CALayer *pl = [gPill layer];
    [pl setShadowColor:[[UIColor blackColor] CGColor]];
    [pl setShadowOpacity:0.18];
    [pl setShadowRadius:12];
    [pl setShadowOffset:CGSizeMake(0, 4)];
    [pl setShadowPath:[[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, w, h) cornerRadius:h / 2] CGPath]];

    UIView *bg;
    if (blur) {
        bg = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:
              dark ? UIBlurEffectStyleSystemMaterialDark : UIBlurEffectStyleSystemMaterialLight]];
    } else {
        bg = [[UIView alloc] init];
        [bg setBackgroundColor:[UIColor colorWithWhite:dark ? 0.11 : 1 alpha:1]];
    }
    [bg setFrame:CGRectMake(0, 0, w, h)];
    [[bg layer] setCornerRadius:h / 2];
    [bg setClipsToBounds:YES];
    [gPill addSubview:bg];

    CGFloat nameW = fmin([name bounds].size.width, w - 32);
    [name setFrame:CGRectMake((w - nameW) / 2, (h - 18) / 2, nameW, 18)];
    [gPill addSubview:name];

    CGSize bs = [bat bounds].size, ps = [pct bounds].size;
    UIView *row = [[UIView alloc] initWithFrame:CGRectMake((w - bs.width - 5 - ps.width) / 2, 26, bs.width + 5 + ps.width, 14)];
    [bat setFrame:CGRectMake(0, (14 - bs.height) / 2, bs.width, bs.height)];
    [pct setFrame:CGRectMake(bs.width + 5, (14 - ps.height) / 2, ps.width, ps.height)];
    [row addSubview:bat];
    [row addSubview:pct];
    [gPill addSubview:row];

    [gHolder addSubview:gPill];
    [gWindow addSubview:gHolder];
    [gWindow setHidden:NO];

    // Same choreography as the original: slide in, then the name shrinks (14 -> 11 pt)
    // and moves up while battery + percentage fade in underneath.
    double slide = fast ? 0.35 : 0.6, second = fast ? 0.55 : 1.0, hold = fast ? 3.0 : 4.0;
    animate(pl, "transform.translation.y", -(top + h + 30), 0, 0, slide, !fast);
    animate([name layer], "transform.scale", 1, 11.0 / 14.0, second, 0.3, NO);
    animate([name layer], "transform.translation.y", 0, -9, second, 0.3, NO);
    animate([row layer], "opacity", 0, 1, second, 0.3, NO);
    animate([row layer], "transform.translation.y", 8, 0, second, 0.3, NO);

    [gCtl performSelector:sel_registerName("pciHide") withObject:nil afterDelay:hold];
    gLastShow = CACurrentMediaTime();
    return YES;
}

static void ctlHide(id self, SEL _cmd) {
    if (!gPill) return;
    double d = prefBool("fasteranimations", NO) ? 0.25 : 0.4;
    CGRect f = [gPill frame];
    animate([gPill layer], "transform.translation.y", 0, -(f.origin.y + f.size.height + 30), 0, d, NO);
    [self performSelector:sel_registerName("pciTeardown") withObject:nil afterDelay:d + 0.05];
}
static void ctlTeardown(id self, SEL _cmd) { teardown(); }

static BOOL showLow(int percent) {
    CFTimeInterval now = CACurrentMediaTime();
    if (now - gLastLow < 8) return YES;     // already shown for this event
    if (!show(KIND_LOW, percent)) return NO;
    gLastLow = now;
    return YES;
}

#pragma mark - Events

static void batteryChanged(void *ctx) {
    int p; BOOL ext;
    if (!readBattery(&p, &ext)) return;
    BOOL plugged = gInited && ext && !gExternal;
    BOOL crossed = gInited && !ext && gPercent > 0 && ((gPercent > 20 && p <= 20) || (gPercent > 10 && p <= 10));
    gInited = YES; gExternal = ext; gPercent = p;
    // 2 s guard: MagSafe renegotiation can briefly drop and restore external power.
    if (plugged && CACurrentMediaTime() - gLastShow > 2) show(KIND_CHARGING, p);
    else if (crossed && prefBool("lowbatteryalert", YES)) showLow(p);
}

static void prefsChanged(CFNotificationCenterRef c, void *obs, CFStringRef n, const void *o, CFDictionaryRef i) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)S(PREFS));
}
static void previewRequested(CFNotificationCenterRef c, void *obs, CFStringRef n, const void *o, CFDictionaryRef i) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)S(PREFS));
    int p = 75; BOOL e;
    readBattery(&p, &e);
    show(KIND_PREVIEW, p);
}

#pragma mark - Replacing the system low battery alert

static BOOL swallowAlert(id item) {
    Class c = objc_getClass("SBLowPowerAlertItem");
    if (!c || ![item isKindOfClass:c] || !prefBool("lowbatteryalert", YES)) return NO;
    int p; BOOL e;
    if (!readBattery(&p, &e)) return NO;
    return showLow(p);                      // if the pill can't be shown, keep the system alert
}
static void (*origActivate)(id, SEL, id);
static void newActivate(id self, SEL _cmd, id item) { if (!swallowAlert(item)) origActivate(self, _cmd, item); }
static void (*origActivateAnim)(id, SEL, id, BOOL);
static void newActivateAnim(id self, SEL _cmd, id item, BOOL a) { if (!swallowAlert(item)) origActivateAnim(self, _cmd, item, a); }

#pragma mark - Hiding the system charging animation

// Only hide Apple's animation where our own indicator is going to appear.
static BOOL hideSystemCharging(void) { return prefBool("hidesystem", YES) && placeAllowed(); }

static BOOL isChargingElement(id e) {
    if (!e) return NO;
    if (strstr(object_getClassName(e), "SBChargingSystemAperture")) return YES;
    SEL s = sel_registerName("elementIdentifier");
    if (![e respondsToSelector:s]) return NO;
    id ident = ((id (*)(id, SEL))objc_msgSend)(e, s);
    return [ident isKindOfClass:[NSString class]] && [ident hasPrefix:S("SBChargingSystemAperture")];
}

// Dynamic Island: never register the charging element.
static id (*origRegCtl)(id, SEL, id);
static id newRegCtl(id self, SEL _cmd, id e) {
    return isChargingElement(e) && hideSystemCharging() ? nil : origRegCtl(self, _cmd, e);
}
static id (*origRegVC)(id, SEL, id);
static id newRegVC(id self, SEL _cmd, id e) {
    return isChargingElement(e) && hideSystemCharging() ? nil : origRegVC(self, _cmd, e);
}
// Devices without a Dynamic Island: the large battery on the Lock Screen.
static void (*origCover)(id, SEL, BOOL, BOOL, BOOL);
static void newCover(id self, SEL _cmd, BOOL visible, BOOL battery, BOOL animated) {
    if (visible && prefBool("hidesystem", YES) && prefBool("lockscreen", YES)) visible = NO;
    origCover(self, _cmd, visible, battery, animated);
}

#pragma mark - Hooking

static void hook(Class c, const char *sel, unsigned nargs, char type, IMP new_, IMP *old) {
    Method m = c ? class_getInstanceMethod(c, sel_registerName(sel)) : NULL;
    if (!m || method_getNumberOfArguments(m) != nargs) return;
    char ret[8]; method_getReturnType(m, ret, sizeof(ret));
    if (ret[0] != type) return;             // signature changed: leave it alone
    *old = method_getImplementation(m);
    if (!class_addMethod(c, sel_registerName(sel), new_, method_getTypeEncoding(m))) method_setImplementation(m, new_);
}

#pragma mark - Startup

static void ctlStart(id self, SEL _cmd) {
    void *io = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (io) {
        pCopyInfo = dlsym(io, "IOPSCopyPowerSourcesInfo");
        pCopyList = dlsym(io, "IOPSCopyPowerSourcesList");
        pGetDesc = dlsym(io, "IOPSGetPowerSourceDescription");
        pCreateSource = dlsym(io, "IOPSNotificationCreateRunLoopSource");
    }
    batteryChanged(NULL);                   // take the initial state without showing anything
    if (pCreateSource) {
        CFRunLoopSourceRef src = pCreateSource(batteryChanged, NULL);
        if (src) { CFRunLoopAddSource(CFRunLoopGetMain(), src, kCFRunLoopCommonModes); CFRelease(src); }
    }
    CFNotificationCenterRef dc = CFNotificationCenterGetDarwinNotifyCenter();
    CFNotificationCenterAddObserver(dc, &gCtl, prefsChanged, (__bridge CFStringRef)S(PREFS "/changed"), NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(dc, &gCtl, previewRequested, (__bridge CFStringRef)S(PREFS "/preview"), NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
    Class ac = objc_getClass("SBAlertItemsController");
    hook(ac, "activateAlertItem:", 3, 'v', (IMP)newActivate, (IMP *)&origActivate);
    hook(ac, "activateAlertItem:animated:", 4, 'v', (IMP)newActivateAnim, (IMP *)&origActivateAnim);
    hook(objc_getClass("SBSystemApertureController"), "registerElement:", 3, '@', (IMP)newRegCtl, (IMP *)&origRegCtl);
    hook(objc_getClass("SBSystemApertureViewController"), "registerElement:", 3, '@', (IMP)newRegVC, (IMP *)&origRegVC);
    hook(objc_getClass("CSCoverSheetViewController"), "_transitionChargingViewToVisible:showBattery:animated:", 5, 'v',
         (IMP)newCover, (IMP *)&origCover);
}

__attribute__((constructor)) static void init(void) {
    @autoreleasepool {
        Class c = objc_allocateClassPair([NSObject class], "PCI17Controller", 0);
        if (!c) return;
        class_addMethod(c, sel_registerName("pciStart"), (IMP)ctlStart, "v@:");
        class_addMethod(c, sel_registerName("pciHide"), (IMP)ctlHide, "v@:");
        class_addMethod(c, sel_registerName("pciTeardown"), (IMP)ctlTeardown, "v@:");
        objc_registerClassPair(c);
        gCtl = [[c alloc] init];
        // Runs once SpringBoard's main run loop is up.
        [gCtl performSelector:sel_registerName("pciStart") withObject:nil afterDelay:2.0];
    }
}
