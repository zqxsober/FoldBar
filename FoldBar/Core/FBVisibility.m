#import "FBVisibility.h"
#import <dlfcn.h>

// Only the opt-in macOS 27 mode loads these private classes.
@protocol FBMenuConfiguration
- (instancetype)initWithAllowedSystemItems:(NSArray<NSNumber *> *)items
                  allowedBundleIdentifiers:(NSArray<NSString *> *)bundles;
@end

@protocol FBMenuRestriction
- (void)activateWithConfiguration:(id)configuration completionHandler:(void (^)(NSError *))completion;
- (void)invalidate;
@end

@implementation FBVisibility {
    id<FBMenuRestriction> _restriction;
}

+ (BOOL)isSupported {
    static BOOL supported;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!dlopen("/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore",
                    RTLD_LOCAL | RTLD_LAZY)) return;
        Class configuration = NSClassFromString(@"MBAssessmentModeConfiguration");
        Class restriction = NSClassFromString(@"MBAssessmentModeAssertion");
        supported = [configuration instancesRespondToSelector:@selector(initWithAllowedSystemItems:allowedBundleIdentifiers:)]
            && [restriction instancesRespondToSelector:@selector(activateWithConfiguration:completionHandler:)]
            && [restriction instancesRespondToSelector:@selector(invalidate)];
    });
    return supported;
}

- (void)activate:(NSArray<NSString *> *)bundles completion:(void (^)(BOOL))completion {
    if (![FBVisibility isSupported] || _restriction != nil) {
        completion(NO);
        return;
    }
    @try {
        // Keep the system items independent of the third-party app selection.
        NSMutableArray *systemItems = [NSMutableArray array];
        for (NSInteger i = 0; i < 64; i++) [systemItems addObject:@(i)];
        id<FBMenuConfiguration> object = [NSClassFromString(@"MBAssessmentModeConfiguration") alloc];
        id config = [object initWithAllowedSystemItems:systemItems allowedBundleIdentifiers:bundles];
        id<FBMenuRestriction> pending = [NSClassFromString(@"MBAssessmentModeAssertion") new];
        if (!config || !pending) {
            completion(NO);
            return;
        }
        _restriction = pending;
        __weak FBVisibility *owner = self;
        [pending activateWithConfiguration:config completionHandler:^(NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                FBVisibility *current = owner;
                if (!current || current->_restriction != pending) {
                    // An expand or reset can race the activation callback.
                    [FBVisibility releaseRestriction:pending];
                    return;
                }
                if (error) [current invalidate];
                completion(error == nil);
            });
        }];
    } @catch (NSException *exception) {
        [self invalidate];
        completion(NO);
    }
}

+ (void)releaseRestriction:(id<FBMenuRestriction>)restriction {
    @try {
        [restriction invalidate];
    } @catch (NSException *exception) {
        NSLog(@"FoldBar: failed to release menu visibility (%@)", exception.name);
    }
}

- (void)invalidate {
    id<FBMenuRestriction> previous = _restriction;
    _restriction = nil;
    if (previous) [FBVisibility releaseRestriction:previous];
}

- (void)dealloc {
    [self invalidate];
}
@end
