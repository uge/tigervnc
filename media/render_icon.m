/* Copyright 2026 TigerVNC team
 * 
 * This is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation; either version 2 of the License, or
 * (at your option) any later version.
 * 
 * This software is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 * 
 * You should have received a copy of the GNU General Public License
 * along with this software; if not, write to the Free Software
 * Foundation, Inc., 59 Temple Place - Suite 330, Boston, MA  02111-1307,
 * USA.
 */

// Renders an SVG in to all the sizes needed for a macOS icon
//
// usage: render_icon icon.svg output.iconset

#import <Cocoa/Cocoa.h>

static BOOL render(NSImage* image, int pixels, NSString* path)
{
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef context =
    CGBitmapContextCreate(NULL, pixels, pixels, 8, 0, space,
                          (uint32_t)kCGImageAlphaPremultipliedLast);
  CGImageRef result;
  NSBitmapImageRep* rep;

  CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
  NSGraphicsContext.currentContext =
    [NSGraphicsContext graphicsContextWithCGContext:context flipped:NO];
  [image drawInRect:NSMakeRect(0, 0, pixels, pixels)
           fromRect:NSZeroRect
          operation:NSCompositingOperationSourceOver fraction:1.0];

  result = CGBitmapContextCreateImage(context);
  rep = [[NSBitmapImageRep alloc] initWithCGImage:result];
  CGImageRelease(result);
  CGContextRelease(context);
  CGColorSpaceRelease(space);

  return [[rep representationUsingType:NSBitmapImageFileTypePNG
                            properties:@{}] writeToFile:path atomically:YES];
}

int main(int argc, char** argv)
{
  @autoreleasepool {
    NSImage* image;
    NSString* dir;

    if (argc != 3) {
      fprintf(stderr, "usage: %s icon.svg output.iconset\n", argv[0]);
      return 1;
    }

    image = [[NSImage alloc] initWithContentsOfFile:@(argv[1])];
    if (image == nil) {
      fprintf(stderr, "Unable to read %s\n", argv[1]);
      return 1;
    }

    dir = @(argv[2]);
    [NSFileManager.defaultManager createDirectoryAtPath:dir
      withIntermediateDirectories:YES attributes:nil error:nil];

    for (int size = 16; size <= 512; size *= 2) {
      NSString* name;

      if (size == 64)
        continue;

      name = [NSString stringWithFormat:@"icon_%dx%d.png", size, size];
      if (!render(image, size, [dir stringByAppendingPathComponent:name]))
        return 1;
      name = [NSString stringWithFormat:@"icon_%dx%d@2x.png", size, size];
      if (!render(image, size * 2, [dir stringByAppendingPathComponent:name]))
        return 1;
    }
  }

  return 0;
}
