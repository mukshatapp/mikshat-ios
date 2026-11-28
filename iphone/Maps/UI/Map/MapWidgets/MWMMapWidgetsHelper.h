#import <UIKit/UIKit.h>

@interface MWMMapWidgetsHelper : NSObject

+ (CGPoint)compassPosition:(CGPoint)position
              surfaceSize:(CGSize)surfaceSize
            carPlayActive:(BOOL)carPlayActive NS_SWIFT_NAME(compassPosition(_:surfaceSize:carPlayActive:));

+ (void)updateAvailableArea:(CGRect)frame;
+ (void)updateLayout:(CGRect)frame;
+ (void)updateLayoutForAvailableArea;

@end
