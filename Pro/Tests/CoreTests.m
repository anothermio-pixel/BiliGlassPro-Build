#import <Foundation/Foundation.h>
#import "BGProCore.h"
#include <stdio.h>
#include <stdlib.h>

@interface FixtureBase : NSObject
- (BOOL)enabled;
- (NSUInteger)count;
@end
@implementation FixtureBase
- (BOOL)enabled { return NO; }
- (NSUInteger)count { return 4; }
@end
@interface FixtureChild : FixtureBase @end
@implementation FixtureChild @end
@interface FixtureSibling : FixtureBase @end
@implementation FixtureSibling @end

#define CHECK(condition) do { if (!(condition)) { NSLog(@"FAIL %s", #condition); return 1; } } while (0)

int main(void) {
    @autoreleasepool {
        NSString *domain = [@"BiliGlassPro.Tests." stringByAppendingString:NSUUID.UUID.UUIDString];
        NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:domain];
        for (NSInteger module = 1; module <= 6; ++module) CHECK(BGProModuleIsEnabled(prefs, (BGProModule)module));
        BGProSetModuleEnabled(prefs, BGProModuleStory, NO);
        NSUserDefaults *reopened = [[NSUserDefaults alloc] initWithSuiteName:domain];
        CHECK(!BGProModuleIsEnabled(reopened, BGProModuleStory));
        CHECK(BGProModuleIsEnabled(reopened, BGProModuleLive));
        BGProSetModuleEnabled(reopened, BGProModuleStory, YES);
        CHECK(BGProModuleIsEnabled(prefs, BGProModuleStory));
        CHECK(!BGProModuleIsEnabled(reopened, (BGProModule)0));
        [prefs removePersistentDomainForName:domain];

        CHECK(BGProMatchesHost(@"tv.danmaku.bilianime", @"9.22.0", @"92200100"));
        CHECK(!BGProMatchesHost(@"test.other", @"9.22.0", @"92200100"));
        CHECK(!BGProMatchesHost(@"tv.danmaku.bilianime", @"9.22.0", @"92200101"));

        SEL method = @selector(enabled);
        __block NSUInteger originalCalls = 0;
        CHECK(BGProInstallOverride(FixtureChild.class, method, @encode(BOOL), NULL, ^IMP(IMP original) {
            return imp_implementationWithBlock(^BOOL(id instance) {
                ++originalCalls;
                return !((BOOL (*)(id, SEL))original)(instance, method);
            });
        }));
        CHECK(![[FixtureBase new] enabled]);
        CHECK(![[FixtureSibling new] enabled]);
        CHECK([[FixtureChild new] enabled]);
        CHECK(originalCalls == 1);
        IMP (^mustNotRun)(IMP) = ^IMP(IMP original) { abort(); };
        CHECK(!BGProInstallOverride(FixtureBase.class, @selector(count), @encode(BOOL), NULL, mustNotRun));
        CHECK(!BGProInstallOverride(FixtureBase.class, NSSelectorFromString(@"missing"), @encode(void), NULL, mustNotRun));
        CHECK([[FixtureBase new] count] == 4);
        CHECK(BGProInstallOverride(FixtureBase.class, @selector(count), @encode(NSUInteger), NULL, ^IMP(IMP original) {
            return imp_implementationWithBlock(^NSUInteger(id instance) {
                return ((NSUInteger (*)(id, SEL))original)(instance, @selector(count)) + 1;
            });
        }));
        CHECK([[FixtureBase new] count] == 5);
        puts("PASS: class-local replacement, original forwarding, ABI checks, version guard and module persistence");
    }
    return 0;
}
