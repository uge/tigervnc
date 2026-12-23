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

#include <assert.h>
#include <string.h>

#include <core/LogWriter.h>
#include <core/string.h>

#include <rfb/CMsgWriter.h>
#include <rfb/ledStates.h>

#define XK_MISCELLANY
#include <rfb/keysymdef.h>

#include "../KeyboardMacOS.h"
#include "../i18n.h"
#include "../parameters.h"
#include "../vncviewer.h"

#include "CConn.h"
#include "Framebuffer.h"
#include "SessionWindow.h"
#include "util.h"

static core::LogWriter vlog("SessionWindow");

// Used for fake key presses for lock key sync
static const int FAKE_KEY_CODE = 0xffff;

@implementation SessionWindowDelegate

- (BOOL)windowShouldClose:(NSWindow*)sender
{
  (void)sender;
  // The window will go away together with the connection
  disconnect();
  return NO;
}

- (void)windowDidBecomeKey:(NSNotification*)notification
{
  (void)notification;
  if (self.owner != nullptr)
    self.owner->windowBecameKey();
}

- (void)windowDidResignKey:(NSNotification*)notification
{
  (void)notification;
  if (self.owner != nullptr)
    self.owner->windowResignedKey();
}

@end

SessionWindow::SessionWindow(int width, int height, CConn* cc_)
  : cc(cc_), framebuffer(nullptr), keyboard(nullptr),
    firstLEDState(true), lastPointerPos(0, 0), lastButtonMask(0),
    pointerTimer(this, &SessionWindow::flushPointer)
{
  NSScreen* screen;
  NSRect area, frame;
  int x, y, w, h;
  bool haveSize, havePosition;
  NSWindowStyleMask style;

  keyboard = new KeyboardMacOS(this);

  // Figure out where we'll end up, so we can use the right scale

  haveSize = havePosition = false;
  if (strcmp(geometry, "") != 0) {
    int matched;
    if (sscanf((const char*)geometry, "+%d+%d", &x, &y) == 2) {
      havePosition = true;
    } else {
      matched = sscanf((const char*)geometry, "%dx%d+%d+%d",
                       &w, &h, &x, &y);
      haveSize = (matched == 2) || (matched == 4);
      havePosition = matched == 4;
      if (!haveSize)
        vlog.error(_("Invalid geometry specified!"));
    }
  }

  screen = nil;
  for (NSScreen* candidate in NSScreen.screens) {
    NSPoint pos;
    if (havePosition)
      pos = NSMakePoint(x, NSMaxY(NSScreen.screens[0].frame) - y - 1);
    else
      pos = NSEvent.mouseLocation;
    if (NSMouseInRect(pos, candidate.frame, NO))
      screen = candidate;
  }
  if (screen == nil)
    screen = NSScreen.mainScreen;

  scale = PixelScale(hiDPIMode == "2x" ? PixelScale::Double
                                       : PixelScale::Native,
                     screen.backingScaleFactor);

  if (!haveSize) {
    w = scale.toWholePoints(width);
    h = scale.toWholePoints(height);
  }

  // Make sure we fit

  style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
          NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;

  area = [NSWindow contentRectForFrameRect:screen.visibleFrame
                                 styleMask:style];
  if ((w > area.size.width) || (h > area.size.height))
    vlog.info(_("Reducing window size to fit on current monitor"));
  if (::maximize || (w > area.size.width))
    w = area.size.width;
  if (::maximize || (h > area.size.height))
    h = area.size.height;

  if (havePosition) {
    // Geometry is the top left corner of everything, from the top left
    // of the primary monitor
    frame = [NSWindow frameRectForContentRect:NSMakeRect(0, 0, w, h)
                                    styleMask:style];
    frame.origin.x = x;
    frame.origin.y = NSMaxY(NSScreen.screens[0].frame) - y -
                     frame.size.height;
    frame = [NSWindow contentRectForFrameRect:frame styleMask:style];
  } else {
    frame = NSMakeRect(floor(NSMidX(area) - w / 2.0),
                       floor(NSMidY(area) - h / 2.0), w, h);
  }

  window = [[NSWindow alloc] initWithContentRect:frame styleMask:style
                                         backing:NSBackingStoreBuffered
                                           defer:NO];
  window.releasedWhenClosed = NO;
  window.tabbingMode = NSWindowTabbingModeDisallowed;
  window.contentMinSize = NSMakeSize(100, 100);

  delegate = [[SessionWindowDelegate alloc] init];
  delegate.owner = this;
  window.delegate = delegate;

  view = [[RemoteView alloc] initWithHandler:this];

  scrollView = [[NSScrollView alloc]
    initWithFrame:NSMakeRect(0, 0, w, h)];
  scrollView.contentView = [[CenteringClipView alloc] init];
  scrollView.drawsBackground = YES;
  scrollView.backgroundColor = [NSColor colorWithSRGBRed:40/255.0
                                                   green:40/255.0
                                                    blue:40/255.0 alpha:1];
  scrollView.borderType = NSNoBorder;
  scrollView.hasHorizontalScroller = YES;
  scrollView.hasVerticalScroller = YES;
  scrollView.autohidesScrollers = YES;
  // The session gets all scroll events, so never move on our own
  scrollView.horizontalScrollElasticity = NSScrollElasticityNone;
  scrollView.verticalScrollElasticity = NSScrollElasticityNone;
  scrollView.automaticallyAdjustsContentInsets = NO;
  scrollView.documentView = view;
  window.contentView = scrollView;

  framebuffer = new Framebuffer(width, height);
  cc->setFramebuffer(framebuffer);
  [view setScale:scale];
  [view setFramebuffer:framebuffer];

  updateCaption();

  // We want most things before AppKit gets a chance to look at them
  keyMonitor = [NSEvent
    addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown |
                                         NSEventMaskKeyUp |
                                         NSEventMaskFlagsChanged
    handler:^NSEvent*(NSEvent* event) {
      return handleKeyEvent(event) ? nil : event;
    }];

  [window makeFirstResponder:view];
  [window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];

  // We might not have ended up where we wanted
  updateScale();
}

SessionWindow::~SessionWindow()
{
  [NSEvent removeMonitor:keyMonitor];
  delegate.owner = nullptr;
  window.delegate = nil;
  // Someone else might hold a reference to these a bit longer
  [view setFramebuffer:nullptr];
  [window orderOut:nil];
  [window close];

  delete keyboard;
}

const rfb::PixelFormat& SessionWindow::getPreferredPF()
{
  return framebuffer->getPF();
}

void SessionWindow::updateWindow()
{
  [view updateContents];
}

void SessionWindow::updateCaption()
{
  window.title = [NSString stringWithFormat:@"%@ - TigerVNC",
                                            toNSString(cc->server.name())];
}

void SessionWindow::resizeFramebuffer(int width, int height)
{
  NSSize old, now;

  if ((width == framebuffer->width()) && (height == framebuffer->height()))
    return;

  vlog.debug("Resizing framebuffer from %dx%d to %dx%d",
             framebuffer->width(), framebuffer->height(), width, height);

  old = NSMakeSize(scale.toWholePoints(framebuffer->width()),
                   scale.toWholePoints(framebuffer->height()));
  now = scrollView.frame.size;

  // The connection will delete the old one
  [view setFramebuffer:nullptr];
  framebuffer = new Framebuffer(width, height);
  cc->setFramebuffer(framebuffer);
  [view setFramebuffer:framebuffer];

  // If we're letting the session match the window perfectly, then keep
  // things that way for the new size, otherwise just keep things like
  // they are.
  if (NSEqualSizes(old, now) &&
      !(window.styleMask & NSWindowStyleMaskFullScreen) && !window.zoomed)
    [window setContentSize:NSMakeSize(scale.toWholePoints(width),
                                      scale.toWholePoints(height))];
}

void SessionWindow::handleOptions()
{
  updateScale();
}

void SessionWindow::updateScale()
{
  PixelScale newScale(hiDPIMode == "2x" ? PixelScale::Double
                                        : PixelScale::Native,
                      window.backingScaleFactor);

  if (newScale == scale)
    return;

  vlog.debug("Now using %g remote pixels per point",
             newScale.pixelsPerPoint());

  scale = newScale;
  [view setScale:scale];
}

void SessionWindow::viewBackingChanged()
{
  // Can be called whilst still being set up
  if (view != nil)
    updateScale();
}

////////////////////////////// Pointer /////////////////////////////////

void SessionWindow::viewPointerEvent(const core::Point& pos,
                                     uint16_t buttonMask)
{
  filterPointerEvent(pos, buttonMask);
}

void SessionWindow::sendPointerEvent(const core::Point& pos,
                                     uint16_t buttonMask)
{
  if (viewOnly)
    return;

  if ((pointerEventInterval == 0) || (buttonMask != lastButtonMask)) {
    pointerTimer.stop();
    lastPointerPos = pos;
    lastButtonMask = buttonMask;
    flushPointer(nullptr);
    return;
  }

  lastPointerPos = pos;
  if (!pointerTimer.isStarted())
    pointerTimer.start(pointerEventInterval);
}

void SessionWindow::flushPointer(core::Timer* /*t*/)
{
  try {
    cc->writer()->writePointerEvent(lastPointerPos, lastButtonMask);
  } catch (std::exception& e) {
    vlog.error("%s", e.what());
    abort_connection_with_unexpected_error(e);
  }
}

////////////////////////////// Keyboard ////////////////////////////////

// Shortcuts that are for us and not the session
static bool isLocalShortcut(NSEvent* event)
{
  NSEventModifierFlags flags;
  NSString* key;

  if (event.type != NSEventTypeKeyDown)
    return false;

  flags = event.modifierFlags & (NSEventModifierFlagCommand |
                                 NSEventModifierFlagControl |
                                 NSEventModifierFlagOption |
                                 NSEventModifierFlagShift);
  key = event.charactersIgnoringModifiers.lowercaseString;
  if (key.length != 1)
    return false;

  if (flags == NSEventModifierFlagCommand)
    return [@"qwnmh," containsString:key];
  if (flags == (NSEventModifierFlagCommand | NSEventModifierFlagControl))
    return [key isEqualToString:@"f"];

  return false;
}

bool SessionWindow::handleKeyEvent(NSEvent* event)
{
  const void* raw = (__bridge const void*)event;

  if (!window.keyWindow || (window.firstResponder != view) ||
      (window.attachedSheet != nil) || (NSApp.modalWindow != nil))
    return false;

  // Special event that means we temporarily lost some input
  if (keyboard->isKeyboardReset(raw)) {
    resetKeyboard();
    return true;
  }

  if (isLocalShortcut(event))
    return false;

  return keyboard->handleEvent(raw);
}

void SessionWindow::handleKeyPress(int systemKeyCode,
                                   uint32_t keyCode, uint32_t keySym)
{
  pressedKeys.insert(systemKeyCode);
  sendKeyPress(systemKeyCode, keyCode, keySym);
}

void SessionWindow::handleKeyRelease(int systemKeyCode)
{
  pressedKeys.erase(systemKeyCode);
  sendKeyRelease(systemKeyCode);
}

void SessionWindow::sendKeyPress(int systemKeyCode,
                                 uint32_t keyCode, uint32_t keySym)
{
  if (viewOnly)
    return;

  try {
    cc->sendKeyPress(systemKeyCode, keyCode, keySym);
  } catch (std::exception& e) {
    vlog.error("%s", e.what());
    abort_connection_with_unexpected_error(e);
  }
}

void SessionWindow::sendKeyRelease(int systemKeyCode)
{
  if (viewOnly)
    return;

  try {
    cc->sendKeyRelease(systemKeyCode);
  } catch (std::exception& e) {
    vlog.error("%s", e.what());
    abort_connection_with_unexpected_error(e);
  }
}

void SessionWindow::resetKeyboard()
{
  try {
    cc->releaseAllKeys();
  } catch (std::exception& e) {
    vlog.error("%s", e.what());
    abort_connection_with_unexpected_error(e);
  }

  keyboard->reset();
  pressedKeys.clear();
}

void SessionWindow::windowBecameKey()
{
  // We may have gotten our lock keys out of sync with the server
  // whilst we didn't have focus. Try to sort this out.
  pushLEDState();
}

void SessionWindow::windowResignedKey()
{
  // We won't get more key events, so reset our knowledge about keys
  resetKeyboard();
}

void SessionWindow::setLEDState(unsigned ledState)
{
  vlog.debug("Got server LED state: 0x%08x", ledState);

  // The first message is just considered to be the server announcing
  // support for this extension. We will push our state to sync up the
  // server when we get focus. If we already have focus we need to push
  // it here though.
  if (firstLEDState) {
    firstLEDState = false;
    if (window.keyWindow)
      pushLEDState();
    return;
  }

  if (viewOnly || !window.keyWindow)
    return;

  keyboard->setLEDState(ledState);
}

void SessionWindow::pushLEDState()
{
  unsigned ledState, difference;

  if (viewOnly)
    return;

  // Server support?
  if (cc->server.ledState() == rfb::ledUnknown)
    return;

  ledState = keyboard->getLEDState();
  if (ledState == rfb::ledUnknown)
    return;

  // macOS has no support for Scroll Lock
  difference = (ledState ^ cc->server.ledState()) & ~rfb::ledScrollLock;

  if (difference & rfb::ledCapsLock) {
    vlog.debug("Inserting fake CapsLock to get in sync with server");
    sendKeyPress(FAKE_KEY_CODE, 0x3a, XK_Caps_Lock);
    sendKeyRelease(FAKE_KEY_CODE);
  }
  if (difference & rfb::ledNumLock) {
    vlog.debug("Inserting fake NumLock to get in sync with server");
    sendKeyPress(FAKE_KEY_CODE, 0x45, XK_Num_Lock);
    sendKeyRelease(FAKE_KEY_CODE);
  }
}
