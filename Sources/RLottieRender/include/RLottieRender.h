//
//  RLottieRender.h
//  rlottie
//
//  Created by Oleg Komaristov on 2025-07-21.
//  Copyright © 2025 MobiLine. All rights reserved.
//

#import <Foundation/Foundation.h>
#if TARGET_OS_OSX
  #import <AppKit/AppKit.h>

  typedef NSImage * RLPlatformImage;
  typedef NSColor * RLPlatformColor;
#else
  #import <UIKit/UIKit.h>

  typedef UIImage * RLPlatformImage;
  typedef UIColor * RLPlatformColor;
#endif

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(int, RLottieRenderingMode) {
  RLottieRenderingModeOriginal,
  RLottieRenderingModeTemplate
};

typedef NS_ENUM(int, MLRLottieStartFrame) {
  MLRLottieStartFrameFirst,
  MLRLottieStartFrameMiddle
};

typedef struct {
  CGSize resolution;
  double scale;
} RLImageSize;

typedef struct {
  MLRLottieStartFrame startFrame;
  RLottieRenderingMode mode;
  double speedMultiplier;
  RLImageSize renderSize;
  double scaleEffect;
} RLottieAnimationConfig;

@interface RLottieAnimationConfigBuilder: NSObject

- (instancetype)bySettingStartFrame:(MLRLottieStartFrame)frame;
- (instancetype)bySettingMode:(RLottieRenderingMode)mode;
- (instancetype)bySettingSpeedMultiplier:(double)multiplier;
- (instancetype)bySettingRenderSize:(RLImageSize)size;
- (instancetype)bySettingScaleEffect:(double)effect;

- (RLottieAnimationConfig)build;

@end

@interface RLottieAnimation: NSObject

@property (nonatomic, readonly) RLottieAnimationConfig configuration;
@property (nonatomic, readonly) size_t frameCount;
@property (nonatomic, readonly) NSTimeInterval duration;

/**
 * Tint color to render image in `RLottieRenderingModeTemplate` mode.
 *
 * @warning Ignored when `RLottieRenderingModeOriginal`.
 */
@property (nonatomic, nullable) RLPlatformColor tintColor;

- (nullable instancetype)initWithFileURL:(NSURL *)fileURL config:(RLottieAnimationConfig)config NS_SWIFT_NAME(init(contentOf:config:));
- (nullable instancetype)initWithData:(NSData *)data config:(RLottieAnimationConfig)config NS_SWIFT_NAME(init(contentOf:config:));

- (nullable RLPlatformImage)renderFrameAtIndex:(size_t)index NS_SWIFT_NAME(renderFrame(at:));

@end

NS_ASSUME_NONNULL_END
