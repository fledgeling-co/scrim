#import "include/ScrimPredicateShim.h"

@implementation ScrimPredicateShim

+ (nullable NSPredicate *)predicateWithFormatOrNil:(NSString *)format {
    @try {
        return [NSPredicate predicateWithFormat:format];
    } @catch (NSException *exception) {
        return nil;
    }
}

+ (nullable NSString *)parseFailureReasonForFormat:(NSString *)format {
    @try {
        (void)[NSPredicate predicateWithFormat:format];
        return nil;
    } @catch (NSException *exception) {
        return exception.reason ?: exception.name;
    }
}

@end
