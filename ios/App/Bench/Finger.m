#import "Finger.h"
#import <objc/message.h>
@interface NSObject (BenchEvents)
- (id)initForTouchAtPoint:(CGPoint)point offset:(double)offset;
- (id)initForTextInput;
- (void)moveToPoint:(CGPoint)point atOffset:(double)offset;
- (void)liftUpAtOffset:(double)offset;
- (void)typeText:(NSString *)text atOffset:(double)offset typingSpeed:(NSUInteger)speed shouldRedact:(BOOL)redact;
- (void)typeKey:(NSString *)key modifiers:(NSUInteger)modifiers atOffset:(double)offset;
- (id)initWithName:(NSString *)name interfaceOrientation:(NSInteger)orientation;
- (void)addPointerEventPath:(id)path;
- (BOOL)synthesizeWithError:(NSError **)error;
@end
@implementation Finger
+ (BOOL)send:(id)path error:(NSError **)error {
    id record = [[NSClassFromString(@"XCSynthesizedEventRecord") alloc] initWithName:@"bench" interfaceOrientation:1];
    [record addPointerEventPath:path];
    return [record synthesizeWithError:error];
}
+ (BOOL)from:(CGPoint)a to:(CGPoint)b hold:(double)hold move:(double)move error:(NSError **)error {
    id path = [[NSClassFromString(@"XCPointerEventPath") alloc] initForTouchAtPoint:a offset:0];
    double t = hold;
    if (move > 0) {
        for (int i = 1; i <= 12; i++) {
            double k = i / 12.0, e = k * (2 - k);
            t = hold + move * k;
            [path moveToPoint:CGPointMake(a.x + (b.x - a.x) * e, a.y + (b.y - a.y) * e) atOffset:t];
        }
        t += 0.12;
    }
    [path liftUpAtOffset:t];
    return [self send:path error:error];
}
+ (BOOL)type:(NSString *)text replacing:(BOOL)all error:(NSError **)error {
    if (all) {
        id keys = [[NSClassFromString(@"XCPointerEventPath") alloc] initForTextInput];
        [keys typeKey:@"a" modifiers:1 << 4 atOffset:0];
        if (![self send:keys error:error]) return NO;
        if (!text.length) text = @"\b";
    }
    id path = [[NSClassFromString(@"XCPointerEventPath") alloc] initForTextInput];
    [path typeText:text atOffset:0 typingSpeed:60 shouldRedact:NO];
    return [self send:path error:error];
}
@end
