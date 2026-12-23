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

#ifdef HAVE_CONFIG_H
#include <config.h>
#endif

#import <IOSurface/IOSurface.h>
#import <QuartzCore/QuartzCore.h>

#include <core/LogWriter.h>

#include "Framebuffer.h"
#include "RemoteView.h"

static core::LogWriter vlog("RemoteView");

// One on screen, one waiting to be shown, and one to draw to
static const int SURFACE_COUNT = 3;

// Distance on a trackpad that is the same as one step on a wheel
static const double WHEEL_STEP = 10.0;

@implementation RemoteView {
  RemoteViewHandler* _handler;
  Framebuffer* _framebuffer;
  PixelScale _scale;

  IOSurfaceRef _surfaces[SURFACE_COUNT];
  core::Region _stale[SURFACE_COUNT];
  int _current;

  NSCursor* _cursor;
  double _wheelX, _wheelY;
}

- (instancetype)initWithHandler:(RemoteViewHandler*)handler
{
  self = [super initWithFrame:NSZeroRect];
  if (self == nil)
    return nil;

  _handler = handler;
  _current = -1;

  self.wantsLayer = YES;
  self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawOnSetNeedsDisplay;
  self.layer.opaque = YES;
  self.layer.contentsGravity = kCAGravityResize;
  // Remote pixels should always be sharp
  self.layer.magnificationFilter = kCAFilterNearest;
  self.layer.minificationFilter = kCAFilterNearest;

  [self addTrackingArea:
    [[NSTrackingArea alloc]
      initWithRect:NSZeroRect
           options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
                   NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
             owner:self userInfo:nil]];

  return self;
}

- (void)dealloc
{
  [self releaseSurfaces];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (void)releaseSurfaces
{
  for (int i = 0; i < SURFACE_COUNT; i++) {
    if (_surfaces[i] != nullptr)
      CFRelease(_surfaces[i]);
    _surfaces[i] = nullptr;
  }
  _current = -1;
}

- (void)createSurfaces
{
  int width, height;
  size_t stride;
  CGColorSpaceRef space;
  CFPropertyListRef spaceData;

  width = _framebuffer->width();
  height = _framebuffer->height();
  stride = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, (size_t)width * 4);

  NSDictionary* properties = @{
    (id)kIOSurfaceWidth: @(width),
    (id)kIOSurfaceHeight: @(height),
    (id)kIOSurfaceBytesPerElement: @4,
    (id)kIOSurfaceBytesPerRow: @(stride),
    (id)kIOSurfacePixelFormat: @((unsigned)kCVPixelFormatType_32BGRA),
  };

  // We don't know anything about the colours of the session, so avoid
  // any conversion by claiming it is the same as the display
  space = self.window.colorSpace.CGColorSpace;
  spaceData = space ? CGColorSpaceCopyPropertyList(space) : nullptr;

  for (int i = 0; i < SURFACE_COUNT; i++) {
    _surfaces[i] = IOSurfaceCreate((__bridge CFDictionaryRef)properties);
    if (_surfaces[i] == nullptr) {
      vlog.error("Failed to create a %dx%d surface", width, height);
      [self releaseSurfaces];
      break;
    }
    if (spaceData != nullptr)
      IOSurfaceSetValue(_surfaces[i], kIOSurfaceColorSpace, spaceData);
    _stale[i].reset(_framebuffer->getRect());
  }

  if (spaceData != nullptr)
    CFRelease(spaceData);
}

- (void)copyRect:(const core::Rect&)r toSurface:(IOSurfaceRef)surface
{
  const uint8_t* src;
  uint8_t* dst;
  int srcStride;
  size_t dstStride;

  src = _framebuffer->getBuffer(r, &srcStride);
  dstStride = IOSurfaceGetBytesPerRow(surface);
  dst = (uint8_t*)IOSurfaceGetBaseAddress(surface) +
        r.tl.y * dstStride + r.tl.x * 4;

  for (int y = r.tl.y; y < r.br.y; y++) {
    const uint32_t* in = (const uint32_t*)src;
    uint32_t* out = (uint32_t*)dst;
    // The unused byte in the framebuffer can be anything, but here it is
    // the alpha
    for (int x = 0; x < r.width(); x++)
      out[x] = in[x] | 0xff000000;
    src += srcStride * 4;
    dst += dstStride;
  }
}

- (void)updateLayer
{
  core::Region damage;
  std::vector<core::Rect> rects;
  int next;

  if (_framebuffer == nullptr) {
    self.layer.contents = nil;
    return;
  }

  if (_surfaces[0] == nullptr) {
    [self createSurfaces];
    if (_surfaces[0] == nullptr)
      return;
  }

  _framebuffer->getDamage(&damage);
  for (core::Region& stale : _stale)
    stale.assign_union(damage);

  if ((_current != -1) && _stale[_current].is_empty())
    return;

  // Avoid anything the window server is still using
  next = -1;
  for (int i = 1; i <= SURFACE_COUNT; i++) {
    int candidate = (_current + i) % SURFACE_COUNT;
    if (candidate == _current)
      continue;
    if ((next == -1) || !IOSurfaceIsInUse(_surfaces[candidate])) {
      next = candidate;
      if (!IOSurfaceIsInUse(_surfaces[candidate]))
        break;
    }
  }

  IOSurfaceLock(_surfaces[next], 0, nullptr);
  _stale[next].get_rects(&rects);
  for (const core::Rect& r : rects)
    [self copyRect:r toSurface:_surfaces[next]];
  IOSurfaceUnlock(_surfaces[next], 0, nullptr);
  _stale[next].clear();

  self.layer.contents = (__bridge id)_surfaces[next];
  _current = next;
}

- (void)setFramebuffer:(Framebuffer*)framebuffer
{
  _framebuffer = framebuffer;
  [self releaseSurfaces];
  [self updateSize];
  self.needsDisplay = YES;
}

- (void)setScale:(const PixelScale&)scale
{
  _scale = scale;
  [self updateSize];
}

- (void)updateSize
{
  if (_framebuffer == nullptr)
    return;
  [self setFrameSize:NSMakeSize(_scale.toPoints(_framebuffer->width()),
                                _scale.toPoints(_framebuffer->height()))];
  [self.window invalidateCursorRectsForView:self];
}

- (void)updateContents
{
  self.needsDisplay = YES;
}

- (void)viewDidChangeBackingProperties
{
  [super viewDidChangeBackingProperties];

  // This can also be a new colour space
  [self releaseSurfaces];
  self.needsDisplay = YES;

  _handler->viewBackingChanged();
}

////////////////////////////// Cursor //////////////////////////////////

- (void)setRemoteCursor:(NSCursor*)cursor
{
  _cursor = cursor;
  [self.window invalidateCursorRectsForView:self];
}

- (void)resetCursorRects
{
  [self addCursorRect:self.visibleRect
               cursor:_cursor ? _cursor : NSCursor.arrowCursor];
}

////////////////////////////// Pointer /////////////////////////////////

- (void)sendEvent:(NSEvent*)event wheel:(uint16_t)wheel
{
  NSPoint pos;

  if (_framebuffer == nullptr)
    return;

  // This includes any fraction, so every remote pixel can be reached
  pos = [self convertPoint:event.locationInWindow fromView:nil];
  _handler->viewPointerEvent(_scale.pixelAt(pos.x, pos.y,
                                            _framebuffer->width(),
                                            _framebuffer->height()),
                             _buttonMask | wheel);
}

static uint16_t eventButton(NSEvent* event)
{
  switch (event.buttonNumber) {
  case 0: return 1 << 0;
  case 1: return 1 << 2;
  case 2: return 1 << 1;
  // Back and forward
  case 3: return 1 << 7;
  case 4: return 1 << 8;
  default: return 0;
  }
}

- (void)pressButton:(NSEvent*)event
{
  _buttonMask |= eventButton(event);
  [self sendEvent:event wheel:0];
}

- (void)releaseButton:(NSEvent*)event
{
  _buttonMask &= ~eventButton(event);
  [self sendEvent:event wheel:0];
}

- (void)mouseDown:(NSEvent*)event { [self pressButton:event]; }
- (void)rightMouseDown:(NSEvent*)event { [self pressButton:event]; }
- (void)otherMouseDown:(NSEvent*)event { [self pressButton:event]; }
- (void)mouseUp:(NSEvent*)event { [self releaseButton:event]; }
- (void)rightMouseUp:(NSEvent*)event { [self releaseButton:event]; }
- (void)otherMouseUp:(NSEvent*)event { [self releaseButton:event]; }
- (void)mouseMoved:(NSEvent*)event { [self sendEvent:event wheel:0]; }
- (void)mouseDragged:(NSEvent*)event { [self sendEvent:event wheel:0]; }
- (void)rightMouseDragged:(NSEvent*)event { [self sendEvent:event wheel:0]; }
- (void)otherMouseDragged:(NSEvent*)event { [self sendEvent:event wheel:0]; }
- (void)mouseEntered:(NSEvent*)event { [self sendEvent:event wheel:0]; }
// We want a last event to help trigger edge stuff
- (void)mouseExited:(NSEvent*)event { [self sendEvent:event wheel:0]; }

- (void)wheel:(double*)total delta:(double)delta event:(NSEvent*)event
     positive:(uint16_t)positive negative:(uint16_t)negative
{
  int steps;

  if (delta == 0)
    return;

  if (event.hasPreciseScrollingDeltas) {
    // Don't carry over anything when changing direction
    if ((*total) * delta < 0)
      *total = 0;
    *total += delta;
    steps = (int)(*total / WHEEL_STEP);
    *total -= steps * WHEEL_STEP;
  } else {
    steps = delta > 0 ? 1 : -1;
  }

  // A quick press of the wheel "button", followed by an immediate release
  for (int i = 0; i < abs(steps); i++) {
    [self sendEvent:event wheel:steps > 0 ? positive : negative];
    [self sendEvent:event wheel:0];
  }
}

- (void)scrollWheel:(NSEvent*)event
{
  [self wheel:&_wheelY delta:event.scrollingDeltaY event:event
     positive:1 << 3 negative:1 << 4];
  [self wheel:&_wheelX delta:event.scrollingDeltaX event:event
     positive:1 << 5 negative:1 << 6];
}

@end

@implementation CenteringClipView

- (NSRect)constrainBoundsRect:(NSRect)proposed
{
  NSRect bounds, document;
  double backing;

  bounds = [super constrainBoundsRect:proposed];
  if (self.documentView == nil)
    return bounds;

  document = self.documentView.frame;
  if (bounds.size.width > document.size.width)
    bounds.origin.x = (document.size.width - bounds.size.width) / 2;
  if (bounds.size.height > document.size.height)
    bounds.origin.y = (document.size.height - bounds.size.height) / 2;

  // Being off by a fraction of a pixel would make everything blurry
  backing = self.window ? self.window.backingScaleFactor : 1.0;
  bounds.origin.x = round(bounds.origin.x * backing) / backing;
  bounds.origin.y = round(bounds.origin.y * backing) / backing;

  return bounds;
}

@end
