//
//  RLottieRender.mm
//  rlottie
//
//  Created by Oleg Komaristov on 2025-07-21.
//  Copyright © 2025 MobiLine. All rights reserved.
//

#import <rlottie.h>
#import <os/lock.h>

#import "RLottieRender.h"

static BOOL RLIsColorsEqual(RLPlatformColor color1, RLPlatformColor color2) {
  if (color1 == color2) {
    return YES;
  }
  return !color1 || ![color1 isEqual:color2];
}

@interface RLCGImageBuffer : NSObject

@property (readonly) void *mutableBytes NS_RETURNS_INNER_POINTER;

+ (instancetype)bufferWithLength:(size_t)length;

/// Don't do any drawing or call any methods after calling this.
- (CGDataProviderRef)createDataProviderAndInvalidate CF_RETURNS_RETAINED;

@end

@implementation RLottieAnimation {
  std::unique_ptr<rlottie::Animation> _animation;
  size_t _srcWidth, _srcHeight, _count, _rate;
  size_t _targetWidth, _outWidth, _outHeight, _targetHeight,
         _bytesPerRow, _bufferSize;
  NSTimeInterval _duration;
  os_unfair_lock _colorLock;
  BOOL _applyingTintColor, _hasColorSpace;
  CGBitmapInfo _bitmapInfo;

  RLottieAnimationConfig _configuration;
  RLPlatformColor _tintColor;
}
@synthesize configuration = _configuration, frameCount = _count;

static void prepareRender(void) {
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    rlottie::configureModelCacheSize(0);
  });
}

static CGColorSpaceRef _colorSpace = NULL;
static os_unfair_lock _colorSpaceLock = OS_UNFAIR_LOCK_INIT;

static CGColorSpaceRef getColorSpace(void) {
  CGColorSpaceRef result = CGColorSpaceRetain(_colorSpace);
  if (result) {
    return result;
  }
  os_unfair_lock_lock(&_colorSpaceLock);
  result = CGColorSpaceRetain(_colorSpace);
  if (!result) {
    result = _colorSpace = CGColorSpaceCreateDeviceRGB();
  }
  os_unfair_lock_unlock(&_colorSpaceLock);
  return result;
}
static void freeColorSpace(void) {
  os_unfair_lock_lock(&_colorSpaceLock);
  if (_colorSpace) {
    size_t retainCount = CFGetRetainCount(_colorSpace);
    CFRelease(_colorSpace);
    if (1 == retainCount) {
      _colorSpace = nil;
    }
  }
  os_unfair_lock_unlock(&_colorSpaceLock);
}

- (void)dealloc {
  _animation = nullptr;
  if (_hasColorSpace) {
    freeColorSpace();
  }
}

static const size_t BitsPerPixel = 32;

- (BOOL)setupWithConfig:(RLottieAnimationConfig *)config {
  _count = MAX(_animation->totalFrame(), 1);
  _duration = _animation->duration();
  _rate = MAX(1, _animation->frameRate());
  if (_rate > 360 || _duration > 9.0) {
    return NO;
  }
  size_t h = 0, w = 0;
  _animation->size(w, h);
  _srcWidth = w;
  _srcHeight = h;
  BOOL hasRenderSize = 0 < config->renderSize.resolution.width
                    && 0 < config->renderSize.resolution.height
                    && fabs(config->renderSize.scale) > 1e-5;
  if (!hasRenderSize) {
    config->renderSize = (RLImageSize){(CGSize){(float)_srcWidth, (float)_srcHeight}, 1.0};
  }
  _configuration = *config;
  _colorLock = OS_UNFAIR_LOCK_INIT;
  _targetWidth = _configuration.renderSize.resolution.width * _configuration.renderSize.scale;
  _targetHeight = _configuration.renderSize.resolution.height * _configuration.renderSize.scale;
  if (1.0 < _configuration.scaleEffect) {
    _outWidth = (size_t)ceil((double)_outWidth * _configuration.scaleEffect);
    _outHeight = (size_t)ceil((double)_outHeight * _configuration.scaleEffect);
  }
  else {
    _outWidth = _targetWidth;
    _outHeight = _targetHeight;
  }
  _bytesPerRow = (_outWidth * BitsPerPixel / 8 + 31) & (~0x1F);
  _bufferSize = _bytesPerRow * _srcHeight;
  return YES;
}

- (nullable instancetype)initWithFileURL:(NSURL *)fileURL config:(RLottieAnimationConfig)config {
  NSParameterAssert(fileURL);
  prepareRender();
  if (self = [super init]) {
    _animation = rlottie::Animation::loadFromFile(fileURL.absoluteURL.path.UTF8String);
    if (nullptr == _animation || ![self setupWithConfig:&config]) {
      return nil;
    }
  }
  return self;
}
- (nullable instancetype)initWithData:(NSData *)data config:(RLottieAnimationConfig)config {
  prepareRender();
  if (self = [super init]) {
    _animation = rlottie::Animation::loadFromData(std::string(reinterpret_cast<const char *>(data.bytes), data.length), "");
    if (nullptr == _animation || ![self setupWithConfig:&config]) {
      return nil;
    }
  }
  return self;
}

- (CGBitmapInfo)bitmapInfo {
  if (0 == _bitmapInfo) {
    _bitmapInfo = kCGBitmapByteOrder32Host | (kCGImageAlphaPremultipliedFirst & kCGBitmapAlphaInfoMask);
  }
  return _bitmapInfo;
}

- (nullable RLPlatformImage)renderFrameAtIndex:(size_t)index {
  if (nullptr == _animation || index >= _count) {
    return nil;
  }
  RLPlatformImage result = nil;
  const BOOL applyScale = fabs(_configuration.scaleEffect - 1.0) > 1e-3;
  @autoreleasepool {
    RLCGImageBuffer *buffer = [RLCGImageBuffer bufferWithLength:_bufferSize];
    if (!buffer) {
      NSAssert(false, @"Unable create output data buffer to render image (size %ld).", _bufferSize);
      return nil;
    }
    os_unfair_lock_lock(&_colorLock);
    try {
      rlottie::Surface surface((uint32_t *)buffer.mutableBytes, _outWidth, _outHeight, _bytesPerRow);
      if (applyScale && _configuration.scaleEffect < 1.0) {
        size_t drawX = 0, drawY = 0, drawWidth = 0, drawHeight = 0;
        drawWidth = (size_t)ceil((double)_outWidth * _configuration.scaleEffect);
        drawHeight = (size_t)ceil((double)_outHeight * _configuration.scaleEffect);
        drawX = ceil((double)(_outWidth - drawWidth) / 2.0);
        drawY = ceil((double)(_outHeight - drawHeight) / 2.0);
        surface.setDrawRegion(drawX, drawY, drawWidth, drawHeight);
      }
      _animation->renderSync(index, surface);
    }
    catch (const std::exception &e) {
      NSAssert(false, @"Unable to render image: %s", e.what());
      return nil;
    }
    catch (...) {
      NSAssert(false, @"Unable to render image: unknown exception");
      return nil;
    }
    os_unfair_lock_unlock(&_colorLock);
    CGImageRef cgImage = NULL;
    CGDataProviderRef dataProvider;
    if ((dataProvider = [buffer createDataProviderAndInvalidate])) {
      __auto_type colorSpace = getColorSpace();
      _hasColorSpace = YES;
      cgImage = CGImageCreate(_outWidth, _outHeight,
                              BitsPerPixel / 4,
                              BitsPerPixel,
                              _bytesPerRow,
                              colorSpace,
                              [self bitmapInfo],
                              dataProvider,
                              nil,
                              true,
                              kCGRenderingIntentDefault);
      CGDataProviderRelease(dataProvider);
      if (cgImage) {
        if (applyScale && _configuration.scaleEffect > 1.0) {
          __auto_type rect = CGRectZero;
          rect.size = CGSizeMake(_targetWidth, _targetHeight);
          rect.origin.x = ceil(((double)_outWidth - CGRectGetWidth(rect)) / 2.0);
          rect.origin.y = ceil(((double)_outHeight - CGRectGetHeight(rect)) / 2.0);
          CGImageRef cropped;
          if ((cropped = CGImageCreateWithImageInRect(cgImage, rect))) {
            CGImageRelease(cgImage);
            cgImage = cropped;
          }
        }
#if TARGET_OS_OSX
        __auto_type imgSize = CGSizeMake(CGImageGetWidth(cgImage), CGImageGetHeight(cgImage));
        result = [[NSImage alloc] initWithCGImage:cgImage size:imgSize];
#else
        result = [UIImage imageWithCGImage:cgImage
                                     scale:_configuration.renderSize.scale
                               orientation:UIImageOrientationUp];
        if (RLottieRenderingModeTemplate == _configuration.mode && !_applyingTintColor) {
          result = [result imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        }
#endif
        CGImageRelease(cgImage);
      }
    }
  }
  return result;
}

- (RLPlatformColor)tintColor {
  return _tintColor;
}
- (void)setTintColor:(RLPlatformColor)color {
  if (RLottieRenderingModeTemplate != _configuration.mode) {
    return;
  }
  os_unfair_lock_lock(&_colorLock);
  if (RLIsColorsEqual(_tintColor, color)) {
    os_unfair_lock_unlock(&_colorLock);
    return;
  }
  _tintColor = color;
  if (_tintColor) {
    CGFloat red, green, blue, alpha;
    BOOL result =
#if TARGET_OS_OSX
    YES;
#endif
    [_tintColor getRed:&red green:&green blue:&blue alpha:&alpha];
    if (!result) {
      NSAssert(false, @"Can't get the tint color's components. %@", _tintColor);
      return;
    }
    _animation->setValue<rlottie::Property::FillColor>("**", rlottie::Color((float)red, (float)green, (float)blue));
    _animation->setValue<rlottie::Property::StrokeColor>("**", rlottie::Color((float)red, (float)green, (float)blue));
    _applyingTintColor = YES;
  }
  os_unfair_lock_unlock(&_colorLock);
}

@end

@implementation RLottieAnimationConfigBuilder {
  RLottieAnimationConfig _config;
}

- (instancetype)init {
  if (self = [super init]) {
    _config.mode = RLottieRenderingModeOriginal;
    _config.startFrame = MLRLottieStartFrameFirst;
    _config.speedMultiplier = 1.0;
    _config.renderSize = (RLImageSize){(CGSize){0, 0}, 1.0};
    _config.scaleEffect = 1;
  }
  return self;
}

- (instancetype)bySettingStartFrame:(MLRLottieStartFrame)frame {
  _config.startFrame = frame;
  return self;
}
- (instancetype)bySettingMode:(RLottieRenderingMode)mode {
  _config.mode = mode;
  return self;
}
- (instancetype)bySettingSpeedMultiplier:(double)multiplier {
  _config.speedMultiplier = multiplier;
  return self;
}
- (instancetype)bySettingRenderSize:(RLImageSize)size {
  _config.renderSize = size;
  return self;
}
- (instancetype)bySettingScaleEffect:(double)effect {
  _config.scaleEffect = effect;
  return self;
}

- (RLottieAnimationConfig)build {
  return _config;
}

@end

#import <sys/mman.h>
#import <mach/mach_init.h>
#import <mach/vm_map.h>
#import <mach/vm_statistics.h>

/**
 * The behavior of this class is modeled on the private function
 * _CGDataProviderCreateWithCopyOfData, which is the function used
 * by CGBitmapContextCreateImage.
 *
 * If the buffer is larger than a page, we use mmap and mark it as
 * read-only when they are finished drawing. Then we wrap the VM
 * in an NSData
 */
@implementation RLCGImageBuffer {
  BOOL _createdData;
  BOOL _isVM;
  NSUInteger _length;
}

+ (instancetype)bufferWithLength:(size_t)length {
  return [[self alloc] initWithLength:length];
}

- (instancetype)initWithLength:(NSUInteger)length {
  if (self = [super init]) {
    _length = length;
    _isVM = (length >= vm_page_size);
    if (_isVM) {
      _mutableBytes = mmap(NULL, length, PROT_WRITE | PROT_READ, MAP_ANONYMOUS | MAP_PRIVATE, VM_MAKE_TAG(VM_MEMORY_COREGRAPHICS_DATA), 0);
      if (_mutableBytes == MAP_FAILED) {
        NSAssert(NO, @"Failed to map for CG image data.");
        _isVM = NO;
      }
    }

    // Check the VM flag again because we may have failed above.
    if (!_isVM) {
      _mutableBytes = malloc(length);
    }
  }
  return self;
}

- (void)dealloc {
  if (!_createdData) {
    [RLCGImageBuffer deallocateBuffer:_mutableBytes length:_length isVM:_isVM];
  }
}

- (CGDataProviderRef)createDataProviderAndInvalidate
{
  NSAssert(!_createdData, @"Should not create data provider from buffer multiple times.");
  _createdData = YES;
  // Mark the pages as read-only.
  if (_isVM) {
    __unused kern_return_t result = vm_protect(mach_task_self(), (vm_address_t)_mutableBytes, _length, true, VM_PROT_READ);
    NSAssert(result == noErr, @"Error marking buffer as read-only: %@", [NSError errorWithDomain:NSMachErrorDomain code:result userInfo:nil]);
  }
  // Wrap in an NSData
  BOOL isVM = _isVM;
  NSData *d = [[NSData alloc] initWithBytesNoCopy:_mutableBytes length:_length deallocator:^(void * _Nonnull bytes, NSUInteger length) {
    [RLCGImageBuffer deallocateBuffer:bytes length:length isVM:isVM];
  }];
  return CGDataProviderCreateWithCFData((__bridge CFDataRef)d);
}

+ (void)deallocateBuffer:(void *)buf length:(NSUInteger)length isVM:(BOOL)isVM {
  if (isVM) {
    __unused kern_return_t result = vm_deallocate(mach_task_self(), (vm_address_t)buf, length);
    NSAssert(result == noErr, @"Failed to unmap cg image buffer: %@", [NSError errorWithDomain:NSMachErrorDomain code:result userInfo:nil]);
  } else {
    free(buf);
  }
}

@end
