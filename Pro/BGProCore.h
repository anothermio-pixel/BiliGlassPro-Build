#import <Foundation/Foundation.h>
#import <mach-o/loader.h>
#import <objc/runtime.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, BGProModule) {
    BGProModuleTabBar = 1,
    BGProModuleSearch,
    BGProModuleComments,
    BGProModuleStory,
    BGProModuleLive,
    BGProModuleMessages,
};

BOOL BGProMatchesHost(NSString * _Nullable version, NSString * _Nullable build,
                      const struct mach_header * _Nullable image);
BOOL BGProModuleIsEnabled(NSUserDefaults *defaults, BGProModule module);
void BGProSetModuleEnabled(NSUserDefaults *defaults, BGProModule module, BOOL enabled);

// Install a class-local override. The factory must produce an IMP with the
// validated signature and use the provided original IMP for forwarding.
BOOL BGProInstallOverride(Class cls, SEL selector, const char *returnType,
                          const char * _Nullable argumentType,
                          IMP _Nullable (^replacement)(IMP original));

NS_ASSUME_NONNULL_END
