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

#import <QuartzCore/QuartzCore.h>

#include <core/LogWriter.h>

#include "Framebuffer.h"
#include "RemoteView.h"
#include "Renderer.h"
#include "Scaler.h"

#include "../parameters.h"

static core::LogWriter vlog("RemoteView");

// Distance on a trackpad that is the same as one step on a wheel
static const double WHEEL_STEP = 10.0;

// Refreshes without anything to do before we stop following the display
static const int IDLE_REFRESHES = 3;

// Seconds without anything to do before we free some memory
static const double TRIM_DELAY = 2.0;

// If nothing has been requested
static const bool METAL_IS_DEFAULT = false;

@interface RemoteView ()
- (void)displayRefreshed;
@end

// The display link keeps its target around, so it can't be the view
@interface RefreshTarget : NSObject
- (instancetype)initWithView:(RemoteView*)view;
- (void)refresh:(id)sender;
@end

@implementation RefreshTarget {
  __weak RemoteView* _view;
}

- (instancetype)initWithView:(RemoteView*)view
{
  self = [super init];
  _view = view;
  return self;
}

- (void)refresh:(id)sender
{
  (void)sender;
  [_view displayRefreshed];
}

@end

@implementation RemoteView {
  RemoteViewHandler* _handler;
  Framebuffer* _framebuffer;
  PixelScale _scale;

  Scaler _scaler;

  // Only what's visible is drawn, as everything can be huge once enlarged
  std::unique_ptr<Renderer> _renderer;
  CALayer* _content;

  // Used to never draw more often than the display can show
  CADisplayLink* _displayLink API_AVAILABLE(macos(14.0));
  int _idleRefreshes;
  bool _pending;

  NSCursor* _cursor;
  double _wheelX, _wheelY;
}

- (instancetype)initWithHandler:(RemoteViewHandler*)handler
{
  self = [super initWithFrame:NSZeroRect];
  if (self == nil)
    return nil;

  _handler = handler;

  self.wantsLayer = YES;
  self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawOnSetNeedsDisplay;
  self.layer.opaque = YES;

  if (renderer != "cpu") {
    if ((renderer == "metal") || METAL_IS_DEFAULT)
      _renderer = createMetalRenderer();
    if ((_renderer == nullptr) && (renderer == "metal"))
      vlog.error("Metal cannot be used, so using the CPU instead");
  }
  if (_renderer == nullptr)
    _renderer = createCpuRenderer();
  [self addContentLayer];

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
  if (@available(macOS 14.0, *))
    [_displayLink invalidate];
  [NSNotificationCenter.defaultCenter removeObserver:self];
  [NSObject cancelPreviousPerformRequestsWithTarget:self];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (void)addContentLayer
{
  _content = _renderer->layer();

  // This should always match the display perfectly, so that nothing more
  // is done to our pixels
  _content.opaque = YES;
  _content.contentsGravity = kCAGravityResize;
  _content.magnificationFilter = kCAFilterNearest;
  _content.minificationFilter = kCAFilterNearest;
  _content.actions = @{ @"contents": NSNull.null, @"bounds": NSNull.null,
                        @"position": NSNull.null,
                        @"contentsScale": NSNull.null };
  [self.layer addSublayer:_content];
}

// Figures out what part of the session can be seen
- (core::Rect)visiblePixels
{
  double backing = _scale.backingPerPoint();
  NSRect rect = self.visibleRect;
  core::Rect visible;

  visible.tl.x = floor(NSMinX(rect) * backing + 1e-3);
  visible.tl.y = floor(NSMinY(rect) * backing + 1e-3);
  visible.br.x = ceil(NSMaxX(rect) * backing - 1e-3);
  visible.br.y = ceil(NSMaxY(rect) * backing - 1e-3);

  return visible.intersect(core::Rect(0, 0, _scaler.width(),
                                      _scaler.height()));
}

- (BOOL)isShown
{
  return (self.window.occlusionState & NSWindowOcclusionStateVisible) != 0;
}

- (void)draw
{
  double backing = _scale.backingPerPoint();
  core::Region damage;
  core::Rect visible;
  NSRect frame;

  _pending = false;

  if (_framebuffer == nullptr)
    return;

  // We'll get back here once someone can see us
  if (![self isShown]) {
    _pending = true;
    return;
  }

  visible = [self visiblePixels];
  if (visible.is_empty())
    return;

  _framebuffer->getDamage(&damage);
  frame = [self convertRectToLayer:
    NSMakeRect(visible.tl.x / backing, visible.tl.y / backing,
               visible.width() / backing, visible.height() / backing)];

  switch (_renderer->draw(damage, visible, frame, backing)) {
  case Renderer::Done:
    break;
  case Renderer::Busy:
    _pending = true;
    [self followDisplay];
    break;
  case Renderer::Failed:
    vlog.error("Switching to drawing using the CPU");
    [_content removeFromSuperlayer];
    _renderer = createCpuRenderer();
    [self addContentLayer];
    _renderer->setColorSpace(self.window.colorSpace.CGColorSpace);
    _renderer->setSource(_framebuffer, &_scaler);
    _renderer->draw(damage, visible, frame, backing);
    break;
  }
}

- (void)updateLayer
{
  [self draw];
  [self followDisplay];
}

- (void)followDisplay
{
  _idleRefreshes = 0;

  if (@available(macOS 14.0, *)) {
    if (_displayLink == nil) {
      _displayLink = [self displayLinkWithTarget:[[RefreshTarget alloc]
                                                   initWithView:self]
                                        selector:@selector(refresh:)];
      [_displayLink addToRunLoop:NSRunLoop.mainRunLoop
                         forMode:NSRunLoopCommonModes];
    }
    _displayLink.paused = NO;
  } else {
    dispatch_async(dispatch_get_main_queue(), ^{ [self displayRefreshed]; });
  }
}

- (void)displayRefreshed
{
  if ((_pending || _renderer->failed()) && [self isShown]) {
    _idleRefreshes = 0;
    [self draw];
    return;
  }

  // Don't keep waking up when there is nothing to do
  if (++_idleRefreshes >= IDLE_REFRESHES) {
    if (@available(macOS 14.0, *))
      _displayLink.paused = YES;
    [NSObject cancelPreviousPerformRequestsWithTarget:self
                                             selector:@selector(trim)
                                               object:nil];
    [self performSelector:@selector(trim) withObject:nil
               afterDelay:TRIM_DELAY];
  }
}

- (void)trim
{
  _renderer->trim();
}

- (void)viewDidMoveToSuperview
{
  NSNotificationCenter* center = NSNotificationCenter.defaultCenter;

  [super viewDidMoveToSuperview];

  // We need to know when other parts of the session becomes visible
  for (NSNotificationName name in @[NSViewBoundsDidChangeNotification,
                                    NSViewFrameDidChangeNotification])
    [center removeObserver:self name:name object:nil];
  if (self.superview == nil)
    return;
  self.superview.postsBoundsChangedNotifications = YES;
  self.superview.postsFrameChangedNotifications = YES;
  for (NSNotificationName name in @[NSViewBoundsDidChangeNotification,
                                    NSViewFrameDidChangeNotification])
    [center addObserver:self selector:@selector(visibleChanged:)
                   name:name object:self.superview];
}

- (void)viewDidMoveToWindow
{
  NSNotificationCenter* center = NSNotificationCenter.defaultCenter;

  [super viewDidMoveToWindow];

  [center removeObserver:self
                    name:NSWindowDidChangeOcclusionStateNotification
                  object:nil];
  if (@available(macOS 14.0, *)) {
    [_displayLink invalidate];
    _displayLink = nil;
  }
  if (self.window == nil)
    return;

  [center addObserver:self selector:@selector(visibleChanged:)
                 name:NSWindowDidChangeOcclusionStateNotification
               object:self.window];
  _renderer->setColorSpace(self.window.colorSpace.CGColorSpace);
}

- (void)visibleChanged:(NSNotification*)notification
{
  (void)notification;
  self.needsDisplay = YES;
}

- (void)setFramebuffer:(Framebuffer*)framebuffer
{
  _framebuffer = framebuffer;
  if (_framebuffer == nullptr)
    _renderer->setSource(nullptr, nullptr);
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
  _renderer->setSource(_framebuffer, &_scaler);
  self.needsDisplay = YES;

  [self setFrameSize:NSMakeSize(_scale.sizeInPoints(_framebuffer->width()),
                                _scale.sizeInPoints(_framebuffer->height()))];
  [self.window invalidateCursorRectsForView:self];
}

- (void)updateContents
{
  bool following = false;

  if (@available(macOS 14.0, *))
    following = (_displayLink != nil) && !_displayLink.paused;

  _pending = true;
  if (![self isShown])
    return;

  // Show things right away if it has been quiet, but after that there is no
  // point in drawing more than once for each refresh of the display
  if (!following)
    [self draw];
  [self followDisplay];
}

- (void)viewDidChangeBackingProperties
{
  [super viewDidChangeBackingProperties];

  // This can also be a new colour space
  _renderer->setColorSpace(self.window.colorSpace.CGColorSpace);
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
