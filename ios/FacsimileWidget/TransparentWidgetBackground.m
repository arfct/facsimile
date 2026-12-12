//
//  TransparentWidgetBackground.m
//  Facsimile Widget
//
//  From arfct/chronograph (`apple/iOS/Widget/TransparentWidgetBackground.m`,
//  6d6da3b), by way of arfct/alchemy, with its names changed to Facsimile's.
//
//  WidgetKit has no public way to opt out of the system's background tile:
//  `containerBackground(.clear, for: .widget)` still sits on a white or dark
//  platter. Whether a widget gets that platter is decided by flags on the
//  widget descriptors the extension sends to the system over XPC. This file
//  intercepts that reply and gives each widget's descriptor a see-through
//  style (FacsimileTileStyles): the glass, a blurred tile of the
//  wallpaper, or no tile at all. Facsimile's widget is on the glass and
//  paints nothing behind its print.
//
//  All of this is private API, looked up by name at runtime. When a name is
//  missing, as it may be on a future iOS, nothing is hooked or changed and the
//  widgets keep the standard platter.
//

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const FacsimileExportedObjectClass =
    @"_TtCC9WidgetKit24WidgetExtensionXPCServer14ExportedObject";
static NSString *const FacsimileDescriptorFetchSelector = @"getAllCurrentDescriptorsWithCompletion:";
static NSString *const FacsimileWidgetDescriptorClass = @"CHSWidgetDescriptor";
/// The kinds given a see-through tile, with the descriptor's background
/// style for each: 2 is the glass, a blurred wallpaper tile; 1 is no tile.
/// On the glass WidgetKit shows a widget's dark render whatever the
/// system's scheme (measured for Quicksilver on a phone, 2026-11-25). The
/// print is white paper in both, so nothing here depends on it.
static NSDictionary<NSString *, NSNumber *> *FacsimileTileStyles(void) {
  return @{
    @"com.artifact.facsimile.latest" : @2,
  };
}

/// Calls a private BOOL setter, if the object has it.
static void FacsimileSetBool(id object, NSString *setterName, BOOL value) {
  SEL setter = NSSelectorFromString(setterName);
  if (![object respondsToSelector:setter]) return;
  ((void (*)(id, SEL, BOOL))objc_msgSend)(object, setter, value);
}

/// Calls a private integer setter, if the object has it.
static void FacsimileSetInteger(id object, NSString *setterName, NSUInteger value) {
  SEL setter = NSSelectorFromString(setterName);
  if (![object respondsToSelector:setter]) return;
  ((void (*)(id, SEL, NSUInteger))objc_msgSend)(object, setter, value);
}

/// Replaces each widget descriptor with a transparent copy while the fetch
/// result is decoded, so the rebuilt result carries the new flags.
@interface FacsimileTransparentDescriptors : NSObject <NSKeyedUnarchiverDelegate>
@end

@implementation FacsimileTransparentDescriptors

- (id)unarchiver:(NSKeyedUnarchiver *)unarchiver didDecodeObject:(id)object {
  Class descriptorClass = NSClassFromString(FacsimileWidgetDescriptorClass);
  if (descriptorClass == Nil || ![object isKindOfClass:descriptorClass]) return object;
  if (![object respondsToSelector:@selector(mutableCopyWithZone:)]) return object;
  SEL kindSelector = NSSelectorFromString(@"kind");
  if (![object respondsToSelector:kindSelector]) return object;
  id kind = ((id (*)(id, SEL))objc_msgSend)(object, kindSelector);
  NSNumber *style = [kind isKindOfClass:[NSString class]] ? FacsimileTileStyles()[kind] : nil;
  if (style == nil) return object;

  id descriptor = [object mutableCopy];
  FacsimileSetBool(descriptor, @"setTransparent:", YES);
  FacsimileSetBool(descriptor, @"setBackgroundRemovable:", YES);
  // Lets the system tint text for legibility against the blur.
  FacsimileSetBool(descriptor, @"setSupportsVibrantContent:", YES);
  FacsimileSetInteger(descriptor, @"setPreferredBackgroundStyle:", style.unsignedIntegerValue);
  return descriptor;
}

@end

/// Round-trips the fetch result through a keyed archive, swapping descriptors
/// on the way back in. Any failure returns the original result unchanged.
static id FacsimileTransparentFetchResult(id result) {
  if (result == nil) return result;

  NSError *error = nil;
  NSData *data = [NSKeyedArchiver archivedDataWithRootObject:result requiringSecureCoding:YES error:&error];
  if (data == nil) return result;

  NSKeyedUnarchiver *unarchiver = [[NSKeyedUnarchiver alloc] initForReadingFromData:data error:&error];
  if (unarchiver == nil) return result;

  FacsimileTransparentDescriptors *substitutor = [FacsimileTransparentDescriptors new];
  unarchiver.delegate = substitutor;
  id rebuilt = [unarchiver decodeObjectOfClass:[result class] forKey:NSKeyedArchiveRootObjectKey];
  [unarchiver finishDecoding];
  return rebuilt ?: result;
}

@interface FacsimileTransparentWidgetBackground : NSObject
@end

@implementation FacsimileTransparentWidgetBackground

+ (void)load {
  Class exportedObject = NSClassFromString(FacsimileExportedObjectClass);
  if (exportedObject == Nil) return;

  SEL selector = NSSelectorFromString(FacsimileDescriptorFetchSelector);
  Method method = class_getInstanceMethod(exportedObject, selector);
  if (method == NULL) return;

  typedef void (*FetchDescriptors)(id, SEL, void (^)(id));
  FetchDescriptors original = (FetchDescriptors)method_getImplementation(method);

  IMP replacement = imp_implementationWithBlock(^(id server, void (^completion)(id)) {
    original(server, selector, ^(id result) {
      completion(FacsimileTransparentFetchResult(result));
    });
  });
  method_setImplementation(method, replacement);
}

@end
