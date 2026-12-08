#import <Flutter/Flutter.h>

@interface AppleDiagnostics : NSObject
- (void)start;
- (BOOL)handle:(FlutterMethodCall *)call result:(FlutterResult)result;
@end
