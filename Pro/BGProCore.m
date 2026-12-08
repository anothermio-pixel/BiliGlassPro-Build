#import "BGProCore.h"
#include <stdlib.h>
#include <string.h>

BOOL BGProMatchesHost(NSString *bundle, NSString *version, NSString *build) {
    return [bundle isEqualToString:@"tv.danmaku.bilianime"] &&
           [version isEqualToString:@"9.22.0"] && [build isEqualToString:@"92200100"];
}

static NSString *BGProPreferenceKey(BGProModule module) {
    return [NSString stringWithFormat:@"BiliGlassPro.module.%ld", (long)module];
}

BOOL BGProModuleIsEnabled(NSUserDefaults *defaults, BGProModule module) {
    if (module < BGProModuleTabBar || module > BGProModuleMessages) return NO;
    id value = [defaults objectForKey:BGProPreferenceKey(module)];
    return [value isKindOfClass:NSNumber.class] ? [value boolValue] : YES;
}

void BGProSetModuleEnabled(NSUserDefaults *defaults, BGProModule module, BOOL enabled) {
    if (module < BGProModuleTabBar || module > BGProModuleMessages) return;
    [defaults setBool:enabled forKey:BGProPreferenceKey(module)];
}

static BOOL BGProTypeMatches(char *actual, const char *expected) {
    BOOL match = actual && strcmp(actual, expected) == 0;
    free(actual);
    return match;
}

BOOL BGProInstallOverride(Class cls, SEL selector, const char *returnType,
                          const char *argumentType, IMP (^replacement)(IMP)) {
    if (!cls || !selector || !returnType || !replacement) return NO;
    unsigned arguments = argumentType ? 3 : 2;
    Method method = class_getInstanceMethod(cls, selector);
    if (!method || method_getNumberOfArguments(method) != arguments) return NO;
    if (!BGProTypeMatches(method_copyReturnType(method), returnType)) return NO;
    if (argumentType && !BGProTypeMatches(method_copyArgumentType(method, 2), argumentType)) return NO;

    IMP original = method_getImplementation(method);
    IMP override = original ? replacement(original) : NULL;
    if (!override) return NO;
    const char *encoding = method_getTypeEncoding(method);
    if (!class_addMethod(cls, selector, override, encoding)) {
        class_replaceMethod(cls, selector, override, encoding);
    }
    return YES;
}
