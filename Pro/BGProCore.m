#import "BGProCore.h"
#include <stdlib.h>
#include <string.h>

BOOL BGProMatchesHost(NSString *version, NSString *build, const struct mach_header *image) {
    if (![version isEqualToString:@"9.22.0"] || ![build isEqualToString:@"92200100"] ||
        !image || image->magic != MH_MAGIC_64 || image->cputype != CPU_TYPE_ARM64 ||
        image->filetype != MH_EXECUTE) {
        return NO;
    }

    static const uint8_t expectedUUID[16] = {
        0x61, 0x5e, 0xcc, 0x51, 0xc3, 0x8a, 0x3e, 0xce,
        0xba, 0xc3, 0x1b, 0x6c, 0x30, 0xb8, 0x36, 0x61,
    };
    if (image->sizeofcmds > 1024 * 1024) return NO;
    const uint8_t *cursor = (const uint8_t *)image + sizeof(struct mach_header_64);
    size_t remaining = image->sizeofcmds;
    BOOL matched = NO;
    for (uint32_t i = 0; i < image->ncmds; ++i) {
        if (remaining < sizeof(struct load_command)) return NO;
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmdsize < sizeof(*command) || command->cmdsize > remaining ||
            command->cmdsize % 8 != 0) return NO;
        if (command->cmd == LC_UUID) {
            if (matched || command->cmdsize != sizeof(struct uuid_command)) return NO;
            const struct uuid_command *uuid = (const struct uuid_command *)cursor;
            if (memcmp(uuid->uuid, expectedUUID, sizeof(expectedUUID)) != 0) return NO;
            matched = YES;
        }
        cursor += command->cmdsize;
        remaining -= command->cmdsize;
    }
    return matched && remaining == 0;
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
