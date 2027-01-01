#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
/// Touches and keys anywhere on the simulated screen, whatever the app in front. For the bench only: it uses XCTest's own event types.
@interface Finger : NSObject
+ (BOOL)from:(CGPoint)a to:(CGPoint)b hold:(double)hold move:(double)move error:(NSError **)error;
+ (BOOL)type:(NSString *)text replacing:(BOOL)all error:(NSError **)error;
@end
