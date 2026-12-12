#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

NS_SWIFT_UI_ACTOR
@interface FBVisibility : NSObject
+ (BOOL)isSupported;
- (void)activate:(NSArray<NSString *> *)bundles completion:(void (^)(BOOL))completion;
- (void)invalidate;
@end

NS_ASSUME_NONNULL_END
