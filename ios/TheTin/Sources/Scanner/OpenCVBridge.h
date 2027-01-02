#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
@interface OpenCVBridge : NSObject
+ (NSString *)opencvVersion;
+ (nullable NSDictionary *)fingerprintForImageBytes:(NSData *)png;
+ (nullable NSDictionary *)fingerprintForPixels:(NSData *)bgra
                                          width:(int)w
                                         height:(int)h
                                    bytesPerRow:(int)stride
    NS_SWIFT_NAME(fingerprint(forPixels:width:height:bytesPerRow:));
+ (int)ransacInliersBetween:(NSData *)descA keypointsA:(NSData *)kpA countA:(int)nA
              andDescriptors:(NSData *)descB keypointsB:(NSData *)kpB countB:(int)nB
    NS_SWIFT_NAME(ransacInliers(between:keypointsA:countA:andDescriptors:keypointsB:countB:));

// MARK: The small scanner (see SmallScannerFormat). All pictures are 4-channel BGRA unless said.
/// Shrinks a picture to w x h at (left, top) of a size x size square, black around it.
+ (void)letterbox:(const void *)bgra width:(int)w height:(int)h bytesPerRow:(int)stride
             into:(void *)out size:(int)size outBytesPerRow:(int)outStride
             left:(int)left top:(int)top width:(int)rw height:(int)rh
    NS_SWIFT_NAME(letterbox(_:width:height:bytesPerRow:into:size:outBytesPerRow:left:top:fitWidth:fitHeight:));
/// Straightens the card whose corners (x, y; top left, top right, bottom right, bottom left) are given.
+ (void)straighten:(const void *)bgra width:(int)w height:(int)h bytesPerRow:(int)stride
           corners:(const float *)xy into:(void *)out width:(int)outW height:(int)outH
    NS_SWIFT_NAME(straighten(_:width:height:bytesPerRow:corners:into:outWidth:outHeight:));
/// Shrinks a tightly packed picture, averaging what falls on each new pixel.
+ (void)shrink:(const void *)bgra width:(int)w height:(int)h
          into:(void *)out width:(int)outW height:(int)outH bytesPerRow:(int)outStride
    NS_SWIFT_NAME(shrink(_:width:height:into:outWidth:outHeight:outBytesPerRow:));
/// The same, in gray: gray first, then smaller. `out` is tightly packed, one byte a pixel.
+ (void)shrinkGray:(const void *)bgra width:(int)w height:(int)h
              into:(void *)out width:(int)outW height:(int)outH
    NS_SWIFT_NAME(shrinkGray(_:width:height:into:outWidth:outHeight:));
@end
NS_ASSUME_NONNULL_END
