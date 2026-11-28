#import "MWMMapWidgetsHelper.h"
#import "MWMMapWidgets.h"

@implementation MWMMapWidgetsHelper

+ (CGPoint)compassPosition:(CGPoint)position
              surfaceSize:(CGSize)surfaceSize
            carPlayActive:(BOOL)carPlayActive
{
  if (!carPlayActive)
    return position;

  // The renderer's widget layout also determines its hit area. Keep the floating
  // compass outside CarPlay's surface; the phone gets its normal pivot on return.
  CGFloat const outsideSurface = -(MAX(surfaceSize.width, surfaceSize.height) + 1024.0);
  return CGPointMake(outsideSurface, outsideSurface);
}

+ (void)updateAvailableArea:(CGRect)frame
{
  [[MWMMapWidgets widgetsManager] updateAvailableArea:frame];
}

+ (void)updateLayout:(CGRect)frame
{
  [[MWMMapWidgets widgetsManager] updateLayout:frame];
}

+ (void)updateLayoutForAvailableArea
{
  [[MWMMapWidgets widgetsManager] updateLayoutForAvailableArea];
}

@end
