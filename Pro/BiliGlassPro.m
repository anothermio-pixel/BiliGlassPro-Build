#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import "BGProCore.h"
#include <math.h>

static char RGBusyKey, BGPlateKey, BGSettingsItemKey, BGAdaptiveButtonKey;
static NSMutableDictionary<NSString *, NSMutableDictionary *> *BGHookStatus;
static NSHashTable<UIView *> *BGPlateTargets;
static BOOL BGTabBarOnAtLaunch, BGStatusScheduled;

static BOOL BGEnabled(BGProModule module) {
    return BGProModuleIsEnabled(NSUserDefaults.standardUserDefaults, module);
}

static void BGWriteStatus(void) {
    if (BGStatusScheduled) return;
    BGStatusScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        BGStatusScheduled = NO;
        NSURL *documents = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory
                                                                 inDomains:NSUserDomainMask].firstObject;
        if (!documents) return;
        NSMutableDictionary *modules = [NSMutableDictionary new];
        for (NSInteger number = BGProModuleTabBar; number <= BGProModuleMessages; ++number) {
            modules[@(number).stringValue] = @(BGEnabled((BGProModule)number));
        }
        NSDictionary *status = @{
            @"bundleIdentifier": NSBundle.mainBundle.bundleIdentifier ?: @"",
            @"build": [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"",
            @"hooks": BGHookStatus ?: @{}, @"enabledModules": modules,
            @"nativeTabBarEnabledThisLaunch": @(BGTabBarOnAtLaunch),
        };
        NSData *json = [NSJSONSerialization dataWithJSONObject:status
                                                       options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:NULL];
        [json writeToURL:[documents URLByAppendingPathComponent:@"BiliGlassPro-status.json"]
                 options:NSDataWritingAtomic error:NULL];
    });
}

static void BGHit(NSString *key) {
    if (!NSThread.isMainThread) return;
    NSMutableDictionary *entry = BGHookStatus[key];
    if (!entry || [entry[@"hit"] boolValue]) return;
    entry[@"hit"] = @YES;
    BGWriteStatus();
}

@interface BGPlateState : NSObject
@property(nonatomic) BGProModule module;
@property(nonatomic, strong) UIVisualEffectView *plate;
@property(nonatomic, strong) UIColor *originalBackground;
@property(nonatomic) UITextBorderStyle originalBorder;
@property(nonatomic) BOOL backgroundChanged, borderChanged, textField, sibling, round;
@end
@implementation BGPlateState
- (void)dealloc {
    UIVisualEffectView *plate = _plate;
    if (!_sibling || !plate) return;
    if (NSThread.isMainThread) [plate removeFromSuperview];
    else dispatch_async(dispatch_get_main_queue(), ^{ [plate removeFromSuperview]; });
}
@end

static BOOL BGValidRect(CGRect rect) {
    return isfinite(rect.origin.x) && isfinite(rect.origin.y) &&
           isfinite(rect.size.width) && isfinite(rect.size.height) &&
           rect.size.width > 1 && rect.size.height > 1;
}

static UIVisualEffectView *BGNewPlate(void) {
    Class effectClass = NSClassFromString(@"UIGlassEffect");
    SEL factory = NSSelectorFromString(@"effectWithStyle:");
    if (![effectClass respondsToSelector:factory]) return nil;
    UIVisualEffect *effect = ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, factory, 0);
    if (!effect) return nil;
    SEL interactive = NSSelectorFromString(@"setInteractive:");
    if ([effect respondsToSelector:interactive]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(effect, interactive, YES);
    }
    UIVisualEffectView *plate = [[UIVisualEffectView alloc] initWithEffect:effect];
    plate.userInteractionEnabled = NO;
    plate.accessibilityElementsHidden = YES;
    plate.isAccessibilityElement = NO;
    plate.layer.cornerCurve = kCACornerCurveContinuous;
    return plate;
}

static void BGCapsule(UIVisualEffectView *plate, CGRect rect, BOOL capsule, CGFloat radius) {
    Class corner = NSClassFromString(@"UICornerConfiguration");
    SEL setCorner = NSSelectorFromString(@"setCornerConfiguration:");
    SEL capsuleConfiguration = NSSelectorFromString(@"capsuleConfiguration");
    if (capsule && [plate respondsToSelector:setCorner] && [corner respondsToSelector:capsuleConfiguration]) {
        id config = ((id (*)(id, SEL))objc_msgSend)(corner, capsuleConfiguration);
        ((void (*)(id, SEL, id))objc_msgSend)(plate, setCorner, config);
    } else {
        CGFloat limit = MIN(CGRectGetWidth(rect), CGRectGetHeight(rect)) * 0.5;
        plate.layer.cornerRadius = capsule ? limit : MIN(MAX(0, radius), limit);
        plate.clipsToBounds = YES;
    }
}

static BGPlateState *BGState(UIView *target, BGProModule module) {
    BGPlateState *state = objc_getAssociatedObject(target, &BGPlateKey);
    if (!state) {
        state = [BGPlateState new];
        state.module = module;
        objc_setAssociatedObject(target, &BGPlateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [BGPlateTargets addObject:target];
    }
    return state;
}

static void BGRestore(UIView *target, BGPlateState *state) {
    [state.plate removeFromSuperview];
    if (state.backgroundChanged && [target.backgroundColor isEqual:UIColor.clearColor]) {
        target.backgroundColor = state.originalBackground;
    }
    state.backgroundChanged = NO;
    state.originalBackground = nil;
    if (state.borderChanged && [target isKindOfClass:UITextField.class]) {
        UITextField *field = (UITextField *)target;
        if (field.borderStyle == UITextBorderStyleNone) field.borderStyle = state.originalBorder;
    }
    state.borderChanged = NO;
}

static void BGAttachGlassPlate(UIView *target, CGRect rect, BOOL capsule, CGFloat cornerRadius) {
    BGPlateState *state = objc_getAssociatedObject(target, &BGPlateKey);
    if (!state || objc_getAssociatedObject(target, &RGBusyKey)) return;
    objc_setAssociatedObject(target, &RGBusyKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        if (!BGEnabled(state.module)) {
            BGRestore(target, state);
            return;
        }
        if (!BGValidRect(rect)) {
            BGRestore(target, state);
            return;
        }
        if (!state.plate) state.plate = BGNewPlate();
        UIVisualEffectView *plate = state.plate;
        if (!plate) return;
        BOOL sizeChanged = !CGSizeEqualToSize(plate.frame.size, rect.size);
        if (!CGRectEqualToRect(plate.frame, rect)) plate.frame = rect;
        if (plate.superview != target || target.subviews.firstObject != plate) {
            [target insertSubview:plate atIndex:0];
            BGCapsule(plate, rect, capsule, cornerRadius);
        } else if (sizeChanged) {
            BGCapsule(plate, rect, capsule, cornerRadius);
        }
        UIColor *color = target.backgroundColor;
        if (![color isEqual:UIColor.clearColor]) {
            state.originalBackground = color;
            state.backgroundChanged = YES;
            target.backgroundColor = UIColor.clearColor;
        }
        if (state.textField) {
            UITextField *field = (UITextField *)target;
            if (field.borderStyle != UITextBorderStyleNone) {
                state.originalBorder = field.borderStyle;
                state.borderChanged = YES;
                field.borderStyle = UITextBorderStyleNone;
            }
        }
    } @finally {
        objc_setAssociatedObject(target, &RGBusyKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static CGRect BGPlateRect(UIView *view, BGPlateState *state) {
    CGRect bounds = view.bounds;
    if (!state.round) return bounds;
    CGFloat side = MIN(CGRectGetWidth(bounds), CGRectGetHeight(bounds));
    return CGRectMake(CGRectGetMidX(bounds) - side * 0.5, CGRectGetMidY(bounds) - side * 0.5, side, side);
}

static void BGDecorate(UIView *view, BGProModule module, BOOL textField) {
    if (!NSThread.isMainThread || ![view isKindOfClass:UIView.class]) return;
    BGPlateState *state = BGState(view, module);
    state.textField = textField && [view isKindOfClass:UITextField.class];
    BGAttachGlassPlate(view, view.bounds, YES, 0);
}

static void BGDecorateLiveGift(UIView *view) {
    if (![view isKindOfClass:UIView.class]) return;
    BGPlateState *state = BGState(view, BGProModuleLive);
    state.round = YES;
    BGAttachGlassPlate(view, BGPlateRect(view, state), YES, 0);
}

static id BGObjectProperty(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static id BGObjectIvar(id object, const char *name) {
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    if (!ivar) return nil;
    const char *type = ivar_getTypeEncoding(ivar);
    // Swift's audited stackView is an object field with an empty encoding.
    if (type && type[0] && type[0] != '@') return nil;
    return object_getIvar(object, ivar);
}

@interface BGStoryTracker : NSObject
@property(nonatomic, strong) CADisplayLink *link;
@property(nonatomic, strong) NSHashTable<UIStackView *> *stacks;
+ (instancetype)shared;
- (void)track:(UIStackView *)stack;
- (void)refresh;
@end

@implementation BGStoryTracker
+ (instancetype)shared {
    static BGStoryTracker *tracker;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tracker = [BGStoryTracker new];
        tracker.stacks = [NSHashTable weakObjectsHashTable];
    });
    return tracker;
}
- (void)track:(UIStackView *)stack {
    if (!NSThread.isMainThread || ![stack isKindOfClass:UIStackView.class]) return;
    BOOL added = ![self.stacks containsObject:stack];
    if (added) [self.stacks addObject:stack];
    if (added || !self.link) [self refresh];
}
- (void)refresh {
    BOOL followsVisibleStack = NO;
    for (UIStackView *stack in self.stacks.allObjects) {
        BGPlateState *state = BGState(stack, BGProModuleStory);
        state.sibling = YES;
        UIView *host = stack.superview;
        if (!BGEnabled(BGProModuleStory) || !stack.window || !host) {
            [state.plate removeFromSuperview];
            continue;
        }
        followsVisibleStack = YES;
        if (stack.hidden || stack.alpha < .01 || !BGValidRect(stack.frame)) {
            [state.plate removeFromSuperview];
            continue;
        }
        if (!state.plate) state.plate = BGNewPlate();
        UIVisualEffectView *plate = state.plate;
        if (!plate) continue;
        CGRect rect = CGRectInset(stack.frame, -6, -6);
        if (!BGValidRect(rect)) continue;
        BOOL sizeChanged = !CGSizeEqualToSize(plate.frame.size, rect.size);
        if (!CGRectEqualToRect(plate.frame, rect)) plate.frame = rect;
        if (plate.alpha != stack.alpha) plate.alpha = stack.alpha;
        if (plate.superview != host) {
            [host insertSubview:plate belowSubview:stack];
            BGCapsule(plate, rect, YES, 0);
        } else if (sizeChanged) {
            BGCapsule(plate, rect, YES, 0);
        }
    }
    if (followsVisibleStack && !self.link) {
        self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
        self.link.preferredFrameRateRange = CAFrameRateRangeMake(15, 30, 30);
        [self.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    } else if (!followsVisibleStack && self.link) {
        [self.link invalidate];
        self.link = nil;
    }
}
- (void)tick:(CADisplayLink *)link { [self refresh]; }
@end

static void BGTrackFeatureView(UIView *view) {
    Class featureClass = objc_lookUpClass("_TtC5Story11FeatureView");
    if (!featureClass) return;
    UIView *parent = view.superview;
    // Some builds invoke the Swift component implementation directly. The
    // audited FeatureView children also identify this stack when they mount.
    for (NSInteger depth = 0; parent && depth < 3; ++depth, parent = parent.superview) {
        if (![parent isKindOfClass:UIStackView.class]) continue;
        UIStackView *stack = (UIStackView *)parent;
        NSUInteger matches = 0;
        for (UIView *child in stack.arrangedSubviews) {
            if ([child isKindOfClass:featureClass]) ++matches;
        }
        if (matches >= 3) [BGStoryTracker.shared track:stack];
        break;
    }
}

static void BGRefreshModule(BGProModule module) {
    for (UIView *target in BGPlateTargets.allObjects) {
        BGPlateState *state = objc_getAssociatedObject(target, &BGPlateKey);
        if (state.module != module || state.sibling) continue;
        if (target.window || !BGEnabled(module)) BGAttachGlassPlate(target, BGPlateRect(target, state), YES, 0);
    }
    if (module == BGProModuleStory) [BGStoryTracker.shared refresh];
    BGWriteStatus();
}

@interface BGProSettingsController : UITableViewController
@end
@implementation BGProSettingsController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"BiliGlass Pro";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(done)];
}
- (void)done { [self dismissViewControllerAnimated:YES completion:nil]; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return 6; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    NSArray *labels = @[@"原生底栏", @"首页与搜索胶囊", @"视频与动态评论",
                        @"竖版视频互动与弹幕", @"直播底部控件", @"私信输入框"];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.textLabel.text = labels[path.row];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UISwitch *toggle = [UISwitch new];
    toggle.tag = path.row + 1;
    toggle.on = BGEnabled((BGProModule)toggle.tag);
    toggle.accessibilityLabel = cell.textLabel.text;
    [toggle addTarget:self action:@selector(toggle:) forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = toggle;
    if (path.row == 0) cell.detailTextLabel.text = @"变更后重新启动 B站";
    return cell;
}
- (void)toggle:(UISwitch *)sender {
    BGProModule module = (BGProModule)sender.tag;
    BGProSetModuleEnabled(NSUserDefaults.standardUserDefaults, module, sender.on);
    BGRefreshModule(module);
}
@end

@interface BGWeakOwner : NSObject
@property(nonatomic, weak) UIViewController *object;
@end
@implementation BGWeakOwner
@end

@interface BGSettingsAction : NSObject
+ (instancetype)shared;
- (void)show:(id)sender;
@end
@implementation BGSettingsAction
+ (instancetype)shared {
    static BGSettingsAction *action;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ action = [BGSettingsAction new]; });
    return action;
}
- (void)show:(id)sender {
    BGWeakOwner *reference = objc_getAssociatedObject(sender, @selector(show:));
    UIViewController *owner = reference.object;
    if (!owner.viewIfLoaded.window || owner.presentedViewController) return;
    BGProSettingsController *settings = [[BGProSettingsController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    [owner presentViewController:[[UINavigationController alloc] initWithRootViewController:settings]
                       animated:YES completion:nil];
    BGWriteStatus();
}
@end

static void BGSetOwner(id sender, UIViewController *controller) {
    BGWeakOwner *owner = [BGWeakOwner new];
    owner.object = controller;
    objc_setAssociatedObject(sender, @selector(show:), owner, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void BGInstallSettingsEntry(UIViewController *controller) {
    if (!NSThread.isMainThread || !controller.isViewLoaded || objc_getAssociatedObject(controller, &RGBusyKey)) return;
    objc_setAssociatedObject(controller, &RGBusyKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        BGSettingsAction *action = BGSettingsAction.shared;
        UIBarButtonItem *item = objc_getAssociatedObject(controller, &BGSettingsItemKey);
        if (!item) {
            item = [[UIBarButtonItem alloc] initWithTitle:@"玻璃设置" style:UIBarButtonItemStylePlain
                                                   target:action action:@selector(show:)];
            BGSetOwner(item, controller);
            objc_setAssociatedObject(controller, &BGSettingsItemKey, item, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        NSArray *existing = controller.navigationItem.rightBarButtonItems ?: @[];
        if (![existing containsObject:item]) {
            controller.navigationItem.rightBarButtonItems = [existing arrayByAddingObject:item];
        }

        UIView *adaptive = BGObjectProperty(controller, @"adaptiveNavigationBar");
        UIButton *button = objc_getAssociatedObject(controller, &BGAdaptiveButtonKey);
        Class navClass = objc_lookUpClass("BFCAdaptiveNavigationBar");
        if (!navClass || ![adaptive isKindOfClass:navClass] ||
            ![adaptive isDescendantOfView:controller.view] || adaptive.hidden) {
            [button removeFromSuperview];
            return;
        }
        if (!button) {
            button = [UIButton buttonWithType:UIButtonTypeSystem];
            [button setImage:[UIImage systemImageNamed:@"sparkles"] forState:UIControlStateNormal];
            button.accessibilityLabel = @"玻璃设置";
            button.translatesAutoresizingMaskIntoConstraints = NO;
            [button addTarget:action action:@selector(show:) forControlEvents:UIControlEventTouchUpInside];
            BGSetOwner(button, controller);
            objc_setAssociatedObject(controller, &BGAdaptiveButtonKey, button, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (button.superview != adaptive) {
            [button removeFromSuperview];
            [adaptive addSubview:button];
            UIView *back = BGObjectProperty(adaptive, @"backButton");
            NSLayoutYAxisAnchor *center = [back isKindOfClass:UIView.class] && [back isDescendantOfView:adaptive]
                ? back.centerYAnchor : adaptive.layoutMarginsGuide.centerYAnchor;
            [NSLayoutConstraint activateConstraints:@[
                [button.trailingAnchor constraintEqualToAnchor:adaptive.trailingAnchor constant:-8],
                [button.centerYAnchor constraintEqualToAnchor:center],
                [button.widthAnchor constraintEqualToConstant:44], [button.heightAnchor constraintEqualToConstant:44],
            ]];
        }
    } @finally {
        objc_setAssociatedObject(controller, &RGBusyKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void BGRegister(NSString *name, NSString *selectorName, const char *returnType,
                       const char *argumentType, IMP (^factory)(IMP, SEL, NSString *)) {
    Class cls = objc_lookUpClass(name.UTF8String);
    SEL selector = NSSelectorFromString(selectorName);
    NSString *key = [NSString stringWithFormat:@"-[%@ %@]", name, selectorName];
    BOOL installed = BGProInstallOverride(cls, selector, returnType, argumentType, ^IMP(IMP original) {
        return factory(original, selector, key);
    });
    BGHookStatus[key] = [@{ @"class": name, @"selector": selectorName,
                           @"installed": @(installed), @"hit": @NO } mutableCopy];
}

static void BGAfterVoid(NSString *className, NSString *selector, void (^callback)(id)) {
    BGRegister(className, selector, @encode(void), NULL, ^IMP(IMP original, SEL cmd, NSString *key) {
        return imp_implementationWithBlock(^(id object) {
            ((void (*)(id, SEL))original)(object, cmd);
            BGHit(key);
            if (NSThread.isMainThread) callback(object);
        });
    });
}

static void BGAfterObject(NSString *className, NSString *selector, void (^callback)(id)) {
    BGRegister(className, selector, @encode(id), NULL, ^IMP(IMP original, SEL cmd, NSString *key) {
        return imp_implementationWithBlock(^id(id object) {
            id result = ((id (*)(id, SEL))original)(object, cmd);
            BGHit(key);
            if (NSThread.isMainThread) callback(result);
            return result;
        });
    });
}

static void BGInstallHooks(void) {
    BGHookStatus = [NSMutableDictionary new];
    BGPlateTargets = [NSHashTable weakObjectsHashTable];
    BGTabBarOnAtLaunch = BGEnabled(BGProModuleTabBar);
    BGRegister(@"BBPhoneTabBarControllerV2", @"usesNativeTabBar", @encode(BOOL), NULL,
        ^IMP(IMP original, SEL cmd, NSString *key) {
            return imp_implementationWithBlock(^BOOL(id object) {
                BGHit(key);
                return BGTabBarOnAtLaunch || ((BOOL (*)(id, SEL))original)(object, cmd);
            });
        });

    BGAfterVoid(@"_TtC10BBListHome13SearchControl", @"layoutSubviews", ^(UIView *view) {
        BGDecorate(view, BGProModuleSearch, NO);
    });
    for (NSString *name in @[@"_TtCC13BBSearchSwift13NavigationBarP33_DF9F251E3B1724E87E1B3CC5CE0B755715SearchTextField",
                             @"BBPhoneSearchTextField"]) {
        BGAfterVoid(name, @"layoutSubviews", ^(UIView *view) { BGDecorate(view, BGProModuleSearch, YES); });
    }

    for (NSString *selector in @[@"layoutSubviews", @"themeChanged"]) {
        BGAfterVoid(@"BFCCommentInputBoxView", selector, ^(id box) {
            BGDecorate(BGObjectProperty(box, @"roundRectView"), BGProModuleComments, NO);
        });
    }

    BGAfterVoid(@"_TtC5Story16STDanmakuToolBar", @"layoutSubviews", ^(UIView *view) {
        BGDecorate(view, BGProModuleStory, NO);
    });
    BGAfterObject(@"_TtC5Story18STDanmakuComponent", @"danmakuView", ^(UIView *view) {
        Class bar = objc_lookUpClass("_TtC5Story16STDanmakuToolBar");
        if (bar && [view isKindOfClass:bar]) BGDecorate(view, BGProModuleStory, NO);
    });
    BGAfterVoid(@"_TtC5Story17FeaturesComponent", @"setupA11yMeta", ^(id component) {
        [BGStoryTracker.shared track:BGObjectIvar(component, "stackView")];
    });
    for (NSString *selector in @[@"layoutSubviews", @"didMoveToWindow"]) {
        BGAfterVoid(@"_TtC5Story11FeatureView", selector, ^(UIView *view) { BGTrackFeatureView(view); });
    }

    BGAfterVoid(@"BBLiveVerticalBottomBar", @"layout", ^(id bar) {
        BGDecorate(BGObjectProperty(bar, @"danmakuView"), BGProModuleLive, NO);
        BGDecorateLiveGift(BGObjectIvar(bar, "_giftButton"));
    });

    BGAfterVoid(@"BBIMConversationChatBar", @"layoutSubviews", ^(id bar) {
        BGDecorate(BGObjectProperty(bar, @"inputContentView"), BGProModuleMessages, NO);
    });
    BGAfterObject(@"BBIMConversationChatBar", @"inputContentView", ^(UIView *view) {
        BGDecorate(view, BGProModuleMessages, NO);
    });

    for (NSString *selector in @[@"viewDidLoad", @"viewDidLayoutSubviews"]) {
        BGAfterVoid(@"BBPhoneSettingMainVC", selector, ^(UIViewController *owner) { BGInstallSettingsEntry(owner); });
    }
    BGRegister(@"BBPhoneSettingMainVC", @"viewWillAppear:", @encode(void), @encode(BOOL),
        ^IMP(IMP original, SEL cmd, NSString *key) {
            return imp_implementationWithBlock(^(UIViewController *owner, BOOL animated) {
                ((void (*)(id, SEL, BOOL))original)(owner, cmd, animated);
                BGHit(key);
                BGInstallSettingsEntry(owner);
            });
        });
    BGWriteStatus();
}

__attribute__((constructor)) static void BGInitialize(void) {
    @autoreleasepool {
        NSBundle *host = NSBundle.mainBundle;
        if (!BGProMatchesHost(host.bundleIdentifier, [host objectForInfoDictionaryKey:@"CFBundleShortVersionString"],
                              [host objectForInfoDictionaryKey:@"CFBundleVersion"])) return;
        if (!NSClassFromString(@"UIGlassEffect")) return;
        if (NSThread.isMainThread) BGInstallHooks();
        else dispatch_async(dispatch_get_main_queue(), ^{ BGInstallHooks(); });
    }
}
