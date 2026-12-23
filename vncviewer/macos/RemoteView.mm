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
#include "Scaler.h"

static core::LogWriter vlog("RemoteView");

// One on screen, one waiting to be shown, and one to draw to
static const int SURFACE_COUNT = 3;

// Distance on a trackpad that is the same as one step on a wheel
static const double WHEEL_STEP = 10.0;

@implementation RemoteView {
  RemoteViewHandler* _handler;
  Framebuffer* _framebuffer;
  PixelScale _scale;

  Scaler _scaler;

  // Only what's visible is drawn, as everything can be huge once enlarged
  CALayer* _content;
  // In backing pixels, from the top left corner of the entire session
  core::Rect _visible;

  IOSurfaceRef _surfaces[SURFACE_COUNT];
  // What needs to be redrawn, in remote pixels...
  core::Region _stale[SURFACE_COUNT];
  // ...unless it was for something else entirely
  core::Rect _drawn[SURFACE_COUNT];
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

  // This should always match the display perfectly, so that nothing more
  // is done to our pixels
  _content = [CALayer layer];
  _content.opaque = YES;
  _content.contentsGravity = kCAGravityResize;
  _content.magnificationFilter = kCAFilterNearest;
  _content.minificationFilter = kCAFilterNearest;
  _content.actions = @{ @"contents": NSNull.null, @"bounds": NSNull.null,
                        @"position": NSNull.null };
  [self.layer addSublayer:_content];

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
  [NSNotificationCenter.defaultCenter removeObserver:self];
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

- (IOSurfaceRef)createSurface
{
  IOSurfaceRef surface;
  size_t stride;
  CGColorSpaceRef space;

  stride = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow,
                                  (size_t)_visible.width() * 4);

  NSDictionary* properties = @{
    (id)kIOSurfaceWidth: @(_visible.width()),
    (id)kIOSurfaceHeight: @(_visible.height()),
    (id)kIOSurfaceBytesPerElement: @4,
    (id)kIOSurfaceBytesPerRow: @(stride),
    (id)kIOSurfacePixelFormat: @((unsigned)kCVPixelFormatType_32BGRA),
  };

  surface = IOSurfaceCreate((__bridge CFDictionaryRef)properties);
  if (surface == nullptr) {
    vlog.error("Failed to create a %dx%d surface",
               _visible.width(), _visible.height());
    return nullptr;
  }

  // We don't know anything about the colours of the session, so avoid
  // any conversion by claiming it is the same as the display
  space = self.window.colorSpace.CGColorSpace;
  if (space != nullptr) {
    CFPropertyListRef data = CGColorSpaceCopyPropertyList(space);
    if (data != nullptr) {
      IOSurfaceSetValue(surface, kIOSurfaceColorSpace, data);
      CFRelease(data);
    }
  }

  return surface;
}

// Figures out what part of the session can be seen
- (void)updateVisible
{
  double backing = _scale.backingPerPoint();
  NSRect rect = self.visibleRect;
  core::Rect visible;

  visible.tl.x = floor(NSMinX(rect) * backing + 1e-3);
  visible.tl.y = floor(NSMinY(rect) * backing + 1e-3);
  visible.br.x = ceil(NSMaxX(rect) * backing - 1e-3);
  visible.br.y = ceil(NSMaxY(rect) * backing - 1e-3);
  visible = visible.intersect(core::Rect(0, 0, _scaler.width(),
                                         _scaler.height()));

  if ((visible.width() != _visible.width()) ||
      (visible.height() != _visible.height()))
    [self releaseSurfaces];
  _visible = visible;
}

- (void)updateLayer
{
  core::Region damage;
  IOSurfaceRef surface;
  uint8_t* data;
  size_t stride;
  const uint8_t* source;
  int sourceStride;
  double backing;
  int next;

  if (_framebuffer == nullptr) {
    _content.contents = nil;
    return;
  }

  [self updateVisible];
  if (_visible.is_empty())
    return;

  _framebuffer->getDamage(&damage);
  for (core::Region& stale : _stale)
    stale.assign_union(damage);

  if ((_current != -1) && _stale[_current].is_empty() &&
      (_drawn[_current] == _visible))
    return;

  // Avoid anything the window server is still using
  next = -1;
  for (int i = 1; i <= SURFACE_COUNT; i++) {
    int candidate = (_current + i) % SURFACE_COUNT;
    if (candidate == _current)
      continue;
    if ((_surfaces[candidate] == nullptr) ||
        !IOSurfaceIsInUse(_surfaces[candidate])) {
      next = candidate;
      break;
    }
    if (next == -1)
      next = candidate;
  }

  if (_surfaces[next] == nullptr) {
    _surfaces[next] = [self createSurface];
    if (_surfaces[next] == nullptr)
      return;
    _drawn[next].clear();
  }

  surface = _surfaces[next];
  source = _framebuffer->getBuffer(_framebuffer->getRect(), &sourceStride);

  IOSurfaceLock(surface, 0, nullptr);
  data = (uint8_t*)IOSurfaceGetBaseAddress(surface);
  stride = IOSurfaceGetBytesPerRow(surface);
  if (_drawn[next] != _visible) {
    _scaler.scale(source, sourceStride * 4, data, stride, _visible);
  } else {
    std::vector<core::Rect> rects;
    _stale[next].get_rects(&rects);
    for (const core::Rect& r : rects) {
      core::Rect out = _scaler.affected(r).intersect(_visible);
      _scaler.scale(source, sourceStride * 4,
                    data + (out.tl.y - _visible.tl.y) * stride +
                    (out.tl.x - _visible.tl.x) * 4, stride, out);
    }
  }
  IOSurfaceUnlock(surface, 0, nullptr);
  _drawn[next] = _visible;
  _stale[next].clear();
  _current = next;

  backing = _scale.backingPerPoint();
  _content.frame = [self convertRectToLayer:
    NSMakeRect(_visible.tl.x / backing, _visible.tl.y / backing,
               _visible.width() / backing, _visible.height() / backing)];
  _content.contents = (__bridge id)surface;
}

- (void)viewDidMoveToSuperview
{
  NSNotificationCenter* center = NSNotificationCenter.defaultCenter;

  [super viewDidMoveToSuperview];

  // We need to know when other parts of the session becomes visible
  [center removeObserver:self];
  if (self.superview == nil)
    return;
  self.superview.postsBoundsChangedNotifications = YES;
  self.superview.postsFrameChangedNotifications = YES;
  for (NSNotificationName name in @[NSViewBoundsDidChangeNotification,
                                    NSViewFrameDidChangeNotification])
    [center addObserver:self selector:@selector(visibleChanged:)
                   name:name object:self.superview];
}

- (void)visibleChanged:(NSNotification*)notification
{
  (void)notification;
  self.needsDisplay = YES;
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

  _scaler = Scaler(_scale.backingPerPixel(), _framebuffer->width(),
                   _framebuffer->height());
  // Everything has to be redrawn, even if it is the same size
  for (core::Rect& drawn : _drawn)
    drawn.clear();
  self.needsDisplay = YES;

  [self setFrameSize:NSMakeSize(_scale.sizeInPoints(_framebuffer->width()),
                                _scale.sizeInPoints(_framebuffer->height()))];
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
