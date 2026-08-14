#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// AC2's deliverable.
///
/// `NSPredicate(format:)` is **not** a throwing initialiser in Swift: a malformed format string
/// raises `NSInvalidArgumentException`, which Swift cannot catch. So the obvious spelling of the
/// criterion — "assert `NSPredicate(format:)` does not throw" — either crashes the whole test
/// process on the first bad rule or, written with `XCTAssertNoThrow`, passes vacuously on every
/// rule including the broken ones. Neither is a gate.
///
/// This has to be Objective-C. There is no Swift construct that catches an `NSException`.
@interface ScrimPredicateShim : NSObject

/// The parsed predicate, or `nil` if parsing raised. Never raises to its caller.
+ (nullable NSPredicate *)predicateWithFormatOrNil:(NSString *)format;

/// The reason of the exception the format raised, or `nil` if it parsed. Returned separately so a
/// failure message can name what was wrong rather than only that something was.
+ (nullable NSString *)parseFailureReasonForFormat:(NSString *)format;

@end

NS_ASSUME_NONNULL_END
