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
#include <stdlib.h>
#include <string.h>

#include <core/LogWriter.h>
#include <core/string.h>
#include <core/time.h>

#include <rfb/CMsgWriter.h>
#include <rfb/Cursor.h>
#include <rfb/ScreenSet.h>
#include <rfb/ledStates.h>

#define XK_LATIN1
#define XK_MISCELLANY
#include <rfb/keysymdef.h>

#include "../KeyboardMacOS.h"
#include "../i18n.h"
#include "../parameters.h"
#include "../vncviewer.h"

#include "CConn.h"
#include "Framebuffer.h"
#include "KeyboardGrab.h"
#include "Prompts.h"
#include "SessionWindow.h"
#include "app.h"
#include "util.h"

static core::LogWriter vlog("SessionWindow");

// Used for fake key presses for lock key sync
static const int FAKE_KEY_CODE = 0xffff;

// Used for fake key presses from the menu
static const int FAKE_CTRL_KEY_CODE = 0x10001;
static const int FAKE_ALT_KEY_CODE = 0x10002;
static const int FAKE_DEL_KEY_CODE = 0x10003;

// The common code assumes that Command is used as Alt on macOS
static const uint32_t ALT_KEY_SYM = XK_Super_L;

// Fraction of the window, at each edge, that causes scrolling
static const int EDGE_SCROLL_SIZE = 16;
// Speed at the very edge
static const int EDGE_SCROLL_SPEED = 16;
static const int EDGE_SCROLL_INTERVAL = 16;

// macOS has no notification for a changed clipboard
static const int CLIPBOARD_INTERVAL = 500;

// The zoom levels that can be picked directly...
static const int MENU_ZOOMS[] = { 100, 125, 150, 175, 200 };
// ...and those that are used when going in and out
static const double ZOOM_STEPS[] = { 50, 67, 75, 80, 90, 100, 110, 125, 150,
                                     175, 200, 250, 300, 350, 400 };

@interface TipView : NSTextField
@end

@implementation TipView
// Must never get in the way of the session
- (NSView*)hitTest:(NSPoint)point { (void)point; return nil; }
@end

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

- (void)windowDidResize:(NSNotification*)notification
{
  (void)notification;
  if (self.owner != nullptr)
    self.owner->windowResized();
}

- (void)windowWillEnterFullScreen:(NSNotification*)notification
{
  (void)notification;
  if (self.owner != nullptr)
    self.owner->windowWillChangeFullScreen();
}

- (void)windowWillExitFullScreen:(NSNotification*)notification
{
  (void)notification;
  if (self.owner != nullptr)
    self.owner->windowWillChangeFullScreen();
}

- (void)windowDidEnterFullScreen:(NSNotification*)notification
{
  (void)notification;
  if (self.owner != nullptr)
    self.owner->windowChangedFullScreen(true);
}

- (void)windowDidExitFullScreen:(NSNotification*)notification
{
  (void)notification;
  if (self.owner != nullptr)
    self.owner->windowChangedFullScreen(true);
}

- (void)windowDidFailToEnterFullScreen:(NSWindow*)window
{
  (void)window;
  if (self.owner != nullptr)
    self.owner->windowChangedFullScreen(false);
}

- (void)windowDidFailToExitFullScreen:(NSWindow*)window
{
  (void)window;
  if (self.owner != nullptr)
    self.owner->windowChangedFullScreen(false);
}

- (void)screensChanged:(NSNotification*)notification
{
  (void)notification;
  if (self.owner != nullptr)
    self.owner->screensChanged();
}

- (void)toggleSessionFullScreen:(id)sender
{
  (void)sender;
  if (self.owner != nullptr)
    self.owner->setFullScreen(!self.owner->isFullScreen());
}

- (void)minimizeSession:(id)sender
{
  (void)sender;
  if (self.owner != nullptr)
    self.owner->minimize();
}

- (void)resizeToSession:(id)sender
{
  (void)sender;
  if (self.owner != nullptr)
    self.owner->resizeToSession();
}

- (void)setZoom:(NSMenuItem*)sender
{
  if (self.owner != nullptr)
    self.owner->setZoom(sender.tag);
}

- (void)setZoomFit:(id)sender
{
  (void)sender;
  if (self.owner != nullptr)
    self.owner->setZoomFit();
}

- (void)setZoomCustom:(id)sender
{
  (void)sender;
  if (self.owner != nullptr)
    self.owner->askZoom();
}

- (void)zoomIn:(id)sender
{
  (void)sender;
  if (self.owner != nullptr)
    self.owner->stepZoom(1);
}

- (void)zoomOut:(id)sender
{
  (void)sender;
  if (self.owner != nullptr)
    self.owner->stepZoom(-1);
}

- (void)toggleMenuKey:(NSMenuItem*)sender
{
  if (self.owner != nullptr)
    self.owner->toggleMenuKey(sender.tag == 1);
}

- (void)sendCtrlAltDel:(id)sender
{
  (void)sender;
  if (self.owner != nullptr)
    self.owner->sendCtrlAltDel();
}

- (void)refreshSession:(id)sender
{
  (void)sender;
  if (self.owner != nullptr)
    self.owner->refresh();
}

- (void)showSessionInfo:(id)sender
{
  (void)sender;
  if (self.owner != nullptr)
    self.owner->showInfo();
}

- (void)disconnectSession:(id)sender
{
  (void)sender;
  disconnect();
}

- (BOOL)validateMenuItem:(NSMenuItem*)item
{
  if (self.owner == nullptr)
    return NO;

  if (item.action == @selector(toggleSessionFullScreen:))
    item.state = self.owner->isFullScreen() ? NSControlStateValueOn
                                            : NSControlStateValueOff;
  if (item.action == @selector(setZoom:))
    item.state = !zoom.isFit() && (zoom.percent() == item.tag) ?
                 NSControlStateValueOn : NSControlStateValueOff;
  if (item.action == @selector(setZoomFit:))
    item.state = zoom.isFit() ? NSControlStateValueOn
                              : NSControlStateValueOff;
  if (item.action == @selector(setZoomCustom:)) {
    bool custom = !zoom.isFit();
    for (int percent : MENU_ZOOMS)
      custom = custom && (zoom.percent() != percent);
    item.state = custom ? NSControlStateValueOn : NSControlStateValueOff;
    item.title = custom ?
      [NSString stringWithFormat:@"%@ (%g%%)...", toNSString(_("Custom")),
       zoom.percent()] :
      [toNSString(_("Custom")) stringByAppendingString:@"..."];
  }
  if (item.action == @selector(zoomIn:))
    return self.owner->currentZoom() < ZoomParameter::MAX;
  if (item.action == @selector(zoomOut:))
    return self.owner->currentZoom() > ZoomParameter::MIN;

  if (item.action == @selector(toggleMenuKey:)) {
    item.state = self.owner->isMenuKeyDown(item.tag == 1) ?
                 NSControlStateValueOn : NSControlStateValueOff;
    return !viewOnly;
  }
  if (item.action == @selector(sendCtrlAltDel:))
    return !viewOnly;
  if (item.action == @selector(resizeToSession:))
    return !self.owner->isFullScreen();

  return YES;
}

@end

static std::string shortcutPrefix(bool justPrefix)
{
  unsigned mask;

  mask = 0;
  for (core::EnumListEntry key : shortcutModifiers)
    mask |= ShortcutHandler::parseModifier(key.getValueStr().c_str());
  if (mask == 0)
    return "";

  return ShortcutHandler::modifierPrefix(mask, justPrefix);
}

static NSString* menuText(const char* text)
{
  // The translations have FLTK style shortcut markers
  return [toNSString(text) stringByReplacingOccurrencesOfString:@"&"
                                                     withString:@""];
}

void addSessionMenuItems(NSMenu* menu, bool contextMenu)
{
  NSMenuItem* item;

  item = [menu addItemWithTitle:menuText(p_("ContextMenu|", "&Full screen"))
                         action:@selector(toggleSessionFullScreen:)
                  keyEquivalent:contextMenu ? @"" : @"f"];
  item.keyEquivalentModifierMask = NSEventModifierFlagCommand |
                                   NSEventModifierFlagControl;
  if (contextMenu)
    [menu addItemWithTitle:menuText(p_("ContextMenu|", "Minimi&ze"))
                    action:@selector(minimizeSession:) keyEquivalent:@""];
  [menu addItemWithTitle:menuText(p_("ContextMenu|",
                                     "Resize &window to session"))
                  action:@selector(resizeToSession:) keyEquivalent:@""];
  if (contextMenu) {
    item = [menu addItemWithTitle:toNSString(_("Zoom")) action:nil
                    keyEquivalent:@""];
    item.submenu = [[NSMenu alloc] init];
    addZoomMenuItems(item.submenu, true);
  }
  [menu addItem:NSMenuItem.separatorItem];
  [menu addItemWithTitle:menuText(p_("ContextMenu|", "&Ctrl"))
                  action:@selector(toggleMenuKey:) keyEquivalent:@""].tag = 0;
  [menu addItemWithTitle:menuText(p_("ContextMenu|", "&Alt"))
                  action:@selector(toggleMenuKey:) keyEquivalent:@""].tag = 1;
  [menu addItemWithTitle:menuText(p_("ContextMenu|", "Send Ctrl-Alt-&Del"))
                  action:@selector(sendCtrlAltDel:) keyEquivalent:@""];
  [menu addItem:NSMenuItem.separatorItem];
  [menu addItemWithTitle:menuText(p_("ContextMenu|", "&Refresh screen"))
                  action:@selector(refreshSession:) keyEquivalent:@""];
  if (contextMenu)
    [menu addItemWithTitle:menuText(p_("ContextMenu|", "&Options..."))
                    action:@selector(showSettings:) keyEquivalent:@""];
  [menu addItemWithTitle:menuText(p_("ContextMenu|", "Connection &info..."))
                  action:@selector(showSessionInfo:) keyEquivalent:@""];
  [menu addItem:NSMenuItem.separatorItem];
  [menu addItemWithTitle:menuText(p_("ContextMenu|", "Disconn&ect"))
                  action:@selector(disconnectSession:) keyEquivalent:@""];
}

void addZoomMenuItems(NSMenu* menu, bool contextMenu)
{
  // Command and Control is used for everything local, as it is otherwise
  // very rare
  auto add = [&](NSString* title, SEL action, NSString* key) {
    NSMenuItem* item = [menu addItemWithTitle:title action:action
                                keyEquivalent:contextMenu ? @"" : key];
    item.keyEquivalentModifierMask = NSEventModifierFlagCommand |
                                     NSEventModifierFlagControl;
    return item;
  };

  for (int percent : MENU_ZOOMS) {
    if (percent == 100)
      add([toNSString(_("Actual Pixels")) stringByAppendingString:@" (100%)"],
          @selector(setZoom:), @"0").tag = percent;
    else
      add([NSString stringWithFormat:@"%d%%", percent],
          @selector(setZoom:), @"").tag = percent;
  }
  add([toNSString(_("Custom")) stringByAppendingString:@"..."],
      @selector(setZoomCustom:), @"");
  [menu addItem:NSMenuItem.separatorItem];
  add(toNSString(_("Fit to Window")), @selector(setZoomFit:), @"9");
  [menu addItem:NSMenuItem.separatorItem];
  add(toNSString(_("Zoom In")), @selector(zoomIn:), @"=");
  if (!contextMenu) {
    // What you get when using shift for the plus sign
    NSMenuItem* item = add(toNSString(_("Zoom In")), @selector(zoomIn:), @"+");
    item.hidden = YES;
    item.allowsKeyEquivalentWhenHidden = YES;
  }
  add(toNSString(_("Zoom Out")), @selector(zoomOut:), @"-");
}

SessionWindow::SessionWindow(int width, int height, CConn* cc_)
  : cc(cc_), framebuffer(nullptr), keyboard(nullptr),
    firstLEDState(true), lastPointerPos(0, 0), lastButtonMask(0),
    pointerTimer(this, &SessionWindow::flushPointer),
    menuCtrlKey(false), menuAltKey(false),
    shortcutBypass(false), shortcutActive(false), keyboardGrabbed(false),
    firstUpdate(true), pendingRemoteResize(false), sentDesktopSize(false),
    lastResize({0, 0}), resizeTimer(this, &SessionWindow::resizeTimeout),
    changingFullScreen(false), multiMonitor(false),
    edgeScrollTimer(this, &SessionWindow::edgeScroll),
    clipboardCount(0), pendingClientClipboard(false),
    clipboardTimer(this, &SessionWindow::checkClipboard),
    currentTip(nil), tipTimer(this, &SessionWindow::showNextTip)
{
  NSScreen* screen;
  NSRect area, frame;
  int x, y, w, h;
  bool haveSize, havePosition;
  NSWindowStyleMask style;

  keyboard = new KeyboardMacOS(this);

  // Needed as soon as the window is being put together
  framebuffer = new Framebuffer(width, height);
  cc->setFramebuffer(framebuffer);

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

  scale = PixelScale(zoom.percent() / 100, screen.backingScaleFactor);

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
  if (zoom.isFit() && !haveSize) {
    // Avoid any borders, as everything will be scaled
    double ratio = MIN(MIN(area.size.width / w, area.size.height / h), 1.0);
    w = MAX(floor(w * ratio), 1);
    h = MAX(floor(h * ratio), 1);
  }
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
  window.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;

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

  updateShortcuts();
  updateCursor();

  [NSNotificationCenter.defaultCenter
    addObserver:delegate selector:@selector(screensChanged:)
           name:NSApplicationDidChangeScreenParametersNotification
         object:nil];

  clipboardCount = NSPasteboard.generalPasteboard.changeCount;
  clipboardTimer.start(CLIPBOARD_INTERVAL);

  // By default we get a slight delay when we warp the pointer, something
  // we don't want or we'll get jerky movement
  CGEventSourceRef source =
    CGEventSourceCreate(kCGEventSourceStateCombinedSessionState);
  if (source != nullptr) {
    CGEventSourceSetLocalEventsSuppressionInterval(source, 0);
    CFRelease(source);
  }

  tips = [NSMutableArray array];

  std::string prefix = shortcutPrefix(false);
  if (!prefix.empty())
    addTip(toNSString(core::format(_("Press %sM to open the context menu"),
                                   prefix.c_str())));

  if (fullScreen)
    setFullScreen(true);
}

SessionWindow::~SessionWindow()
{
  ungrabKeyboard();
  if (multiMonitor)
    NSApp.presentationOptions = NSApplicationPresentationDefault;
  [NSNotificationCenter.defaultCenter removeObserver:delegate];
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
  if (firstUpdate) {
    firstUpdate = false;
    remoteResize();
  }

  [view updateContents];
}

void SessionWindow::updateCaption()
{
  NSString* format;

  if (keyboardGrabbed)
    format = toNSString(_("%s - TigerVNC (keyboard grabbed)"));
  else
    format = toNSString(_("%s - TigerVNC"));

  window.title = [format
    stringByReplacingOccurrencesOfString:@"%s"
                              withString:toNSString(cc->server.name())];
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

  if (zoom.isFit()) {
    updateScale();
    return;
  }

  // If we're letting the session match the window perfectly, then keep
  // things that way for the new size, otherwise just keep things like
  // they are.
  if (NSEqualSizes(old, now) && !changingFullScreen &&
      !isFullScreen() && !window.zoomed)
    fitWindow();
}

// Makes the window perfectly match the session, if there is room for it
void SessionWindow::fitWindow()
{
  NSRect area, frame;
  NSSize size;

  if (isFullScreen())
    return;

  size = NSMakeSize(scale.toWholePoints(framebuffer->width()),
                    scale.toWholePoints(framebuffer->height()));

  if (window.screen != nil) {
    area = window.screen.visibleFrame;
    frame = [window contentRectForFrameRect:area];
    size.width = MIN(size.width, frame.size.width);
    size.height = MIN(size.height, frame.size.height);
  }

  // Keep the top left corner in place, unless we'd end up outside
  frame = [window frameRectForContentRect:
    NSMakeRect(0, 0, size.width, size.height)];
  frame.origin.x = NSMinX(window.frame);
  frame.origin.y = NSMaxY(window.frame) - frame.size.height;
  if (window.screen != nil) {
    frame.origin.x = MAX(MIN(NSMinX(frame), NSMaxX(area) - NSWidth(frame)),
                         NSMinX(area));
    frame.origin.y = MAX(MIN(NSMinY(frame), NSMaxY(area) - NSHeight(frame)),
                         NSMinY(area));
  }

  [window setFrame:frame display:YES];
}

void SessionWindow::handleOptions()
{
  updateScale();
  updateShortcuts();
  updateCursor();

  // Also needed when already in full screen as the monitors might have
  // changed
  if (fullScreen || isFullScreen())
    setFullScreen(fullScreen);

  remoteResize();
}

void SessionWindow::updateScale()
{
  NSClipView* clip = scrollView.contentView;
  double factor;
  NSPoint center;
  NSRect bounds;
  bool matched;

  // Scroll bars would change the available size, and we'd never be done
  scrollView.hasHorizontalScroller = !isFullScreen() && !zoom.isFit();
  scrollView.hasVerticalScroller = !isFullScreen() && !zoom.isFit();

  if (zoom.isFit())
    factor = PixelScale::fit(scrollView.frame.size.width,
                             scrollView.frame.size.height,
                             window.backingScaleFactor,
                             framebuffer->width(), framebuffer->height());
  else
    factor = zoom.percent() / 100;

  PixelScale newScale(factor, window.backingScaleFactor);

  if (newScale == scale)
    return;

  vlog.debug("Now using %g physical pixels per remote pixel", factor);

  matched = NSEqualSizes(scrollView.frame.size,
    NSMakeSize(scale.toWholePoints(framebuffer->width()),
               scale.toWholePoints(framebuffer->height())));

  // Which part of the session are we looking at?
  center = NSMakePoint(NSMidX(clip.bounds) / scale.toPoints(1),
                       NSMidY(clip.bounds) / scale.toPoints(1));

  scale = newScale;
  [view setScale:scale];
  updateCursor();

  // Either the session has to adjust to the window, or the other way
  // around
  if (!zoom.isFit()) {
    if (::remoteResize && !viewOnly && cc->server.supportsSetDesktopSize)
      remoteResize();
    else if (matched && !changingFullScreen)
      fitWindow();
  }

  bounds = clip.bounds;
  bounds.origin.x = center.x * scale.toPoints(1) - NSWidth(bounds) / 2;
  bounds.origin.y = center.y * scale.toPoints(1) - NSHeight(bounds) / 2;
  bounds = [clip constrainBoundsRect:bounds];
  [clip scrollToPoint:bounds.origin];
  [scrollView reflectScrolledClipView:clip];
}

void SessionWindow::viewBackingChanged()
{
  // Can be called whilst still being set up
  if (view != nil)
    updateScale();
}

//////////////////////////// Remote resize /////////////////////////////

void SessionWindow::windowResized()
{
  if (zoom.isFit())
    updateScale();
  if (!changingFullScreen)
    remoteResize();
}

void SessionWindow::setDesktopSizeDone(unsigned result)
{
  pendingRemoteResize = false;

  if (result != 0)
    return;

  // We might have resized again whilst waiting for the previous
  // request, so check if we are in sync
  remoteResize();
}

void SessionWindow::resizeTimeout(core::Timer* /*t*/)
{
  remoteResize();
}

void SessionWindow::remoteResize()
{
  NSSize area;
  int width, height;
  bool explicitSize;
  rfb::ScreenSet layout;
  rfb::ScreenSet::const_iterator iter;

  if (viewOnly || !::remoteResize || !cc->server.supportsSetDesktopSize)
    return;

  // Don't pester the server with a resize until we have our final size
  if (changingFullScreen || firstUpdate)
    return;

  // The session is adjusted to the window in another way
  if (zoom.isFit() && (sentDesktopSize || (strcmp(desktopSize, "") == 0)))
    return;

  // Rate limit to one pending resize at a time
  if (pendingRemoteResize)
    return;

  // And no more than once every 100ms
  if (core::msSince(&lastResize) < 100) {
    resizeTimer.start(100 - core::msSince(&lastResize));
    return;
  }

  // The session works with pixels, not points
  area = scrollView.frame.size;
  width = scale.sessionSize(area.width, cc->server.width());
  height = scale.sessionSize(area.height, cc->server.height());

  explicitSize = false;
  if (!sentDesktopSize && (strcmp(desktopSize, "") != 0)) {
    // An explicit size has been requested

    if (sscanf(desktopSize, "%dx%d", &width, &height) != 2)
      return;

    sentDesktopSize = true;
    explicitSize = true;
  }

  if (multiMonitor && !explicitSize) {
    // Report all the monitors that we cover
    for (NSScreen* screen in NSScreen.screens) {
      NSRect frame = NSIntersectionRect(screen.frame, window.frame);
      core::Rect r;
      uint32_t id;

      if (!NSEqualRects(frame, screen.frame))
        continue;

      r.tl.x = scale.toPixels(NSMinX(frame) - NSMinX(window.frame));
      r.tl.y = scale.toPixels(NSMaxY(window.frame) - NSMaxY(frame));
      r.br.x = r.tl.x + scale.toPixels(NSWidth(frame));
      r.br.y = r.tl.y + scale.toPixels(NSHeight(frame));

      // Reuse any existing screen with the same dimensions...
      for (iter = cc->server.screenLayout().begin();
           iter != cc->server.screenLayout().end(); ++iter) {
        if (iter->dimensions == r)
          break;
      }
      if (iter != cc->server.screenLayout().end()) {
        layout.add_screen(*iter);
        continue;
      }

      // ...otherwise we need a new one, with an unused id
      while (true) {
        id = arc4random();
        for (iter = cc->server.screenLayout().begin();
             iter != cc->server.screenLayout().end(); ++iter) {
          if (iter->id == id)
            break;
        }
        if (iter == cc->server.screenLayout().end())
          break;
      }
      layout.add_screen(rfb::Screen(id, r.tl.x, r.tl.y,
                                    r.width(), r.height(), 0));
    }

    if (layout.num_screens() == 0)
      layout.add_screen(rfb::Screen(0, 0, 0, width, height, 0));
  } else {
    // Otherwise we just report a single virtual screen that covers the
    // entire framebuffer. Keep the first one, which we assume is the
    // "primary".
    layout = cc->server.screenLayout();
    if (layout.num_screens() == 0)
      layout.add_screen(rfb::Screen());
    while (layout.num_screens() > 1) {
      iter = layout.begin();
      ++iter;
      layout.remove_screen(iter->id);
    }
    layout.begin()->dimensions.setXYWH(0, 0, width, height);
  }

  // Do we actually change anything?
  if ((width == cc->server.width()) &&
      (height == cc->server.height()) &&
      (layout == cc->server.screenLayout()))
    return;

  vlog.debug("Requesting framebuffer resize from %dx%d to %dx%d",
             cc->server.width(), cc->server.height(), width, height);

  char buffer[2048];
  layout.print(buffer, sizeof(buffer));
  if (!layout.validate(width, height)) {
    vlog.error(_("Invalid screen layout computed for resize request!"));
    vlog.error("%s", buffer);
    return;
  }
  vlog.debug("%s", buffer);

  pendingRemoteResize = true;
  gettimeofday(&lastResize, nullptr);
  try {
    cc->writer()->writeSetDesktopSize(width, height, layout);
  } catch (std::exception& e) {
    vlog.error("%s", e.what());
    abort_connection_with_unexpected_error(e);
  }
}

///////////////////////////// Full screen //////////////////////////////

bool SessionWindow::isFullScreen()
{
  return multiMonitor ||
         ((window.styleMask & NSWindowStyleMaskFullScreen) != 0);
}

// The monitors to cover, if it is anything else than the current one
std::set<int> SessionWindow::fullScreenMonitors()
{
  std::set<int> monitors;

  if (fullScreenMode == "all") {
    for (int i = 0; i < (int)NSScreen.screens.count; i++)
      monitors.insert(i);
  } else if (fullScreenMode == "selected") {
    monitors = fullScreenSelectedMonitors.getMonitors();
  }

  if ((monitors.size() == 1) &&
      [NSScreen.screens[*monitors.begin()] isEqual:window.screen])
    monitors.clear();

  return monitors;
}

void SessionWindow::setFullScreen(bool enable)
{
  std::set<int> monitors;
  bool native;

  // We'll check that things are as they should when it is done
  if (changingFullScreen) {
    fullScreen.setParam(enable);
    return;
  }

  native = (window.styleMask & NSWindowStyleMaskFullScreen) != 0;
  if (enable)
    monitors = fullScreenMonitors();

  fullScreen.setParam(enable);

  if (window.miniaturized)
    [window deminiaturize:nil];

  if (native != (enable && monitors.empty())) {
    if (multiMonitor)
      leaveMultiMonitor();
    // Any change to multiple monitors is done once this has finished
    [window toggleFullScreen:nil];
    return;
  }

  if (!monitors.empty())
    enterMultiMonitor(monitors);
  else if (multiMonitor)
    leaveMultiMonitor();
}

void SessionWindow::enterMultiMonitor(const std::set<int>& monitors)
{
  NSRect frame;
  bool entering;

  frame = NSZeroRect;
  for (int index : monitors) {
    NSRect r = NSScreen.screens[index].frame;
    frame = NSIsEmptyRect(frame) ? r : NSUnionRect(frame, r);
  }

  entering = !multiMonitor;
  if (!entering && NSEqualRects(window.frame, frame))
    return;

  if ((monitors.size() > 1) && NSScreen.screensHaveSeparateSpaces)
    addTip(toNSString(_("Turn off \"Displays have separate Spaces\" in "
                        "System Settings to use multiple monitors")));

  changingFullScreen = true;
  if (entering) {
    savedFrame = window.frame;
    savedStyle = window.styleMask;
    multiMonitor = true;
    // This has to be in place first, or we'll be kept below the menu bar
    NSApp.presentationOptions = NSApplicationPresentationHideDock |
                                NSApplicationPresentationHideMenuBar;
    window.styleMask = NSWindowStyleMaskBorderless;
  }
  [window setFrame:frame display:YES];
  [window makeKeyAndOrderFront:nil];
  [window makeFirstResponder:view];
  windowChangedFullScreen(true);
}

void SessionWindow::leaveMultiMonitor()
{
  changingFullScreen = true;
  multiMonitor = false;
  NSApp.presentationOptions = NSApplicationPresentationDefault;
  window.styleMask = savedStyle;
  updateCaption();
  [window setFrame:savedFrame display:YES];
  [window makeKeyAndOrderFront:nil];
  [window makeFirstResponder:view];
  windowChangedFullScreen(true);
}

void SessionWindow::windowWillChangeFullScreen()
{
  changingFullScreen = true;
}

void SessionWindow::windowChangedFullScreen(bool success)
{
  bool active;

  changingFullScreen = false;
  active = isFullScreen();

  // Did something else happen whilst we were busy?
  if (success && fullScreen && !active && !fullScreenMonitors().empty()) {
    enterMultiMonitor(fullScreenMonitors());
    return;
  }

  fullScreen.setParam(active);

  // The edges scroll instead
  scrollView.hasHorizontalScroller = !active && !zoom.isFit();
  scrollView.hasVerticalScroller = !active && !zoom.isFit();
  updateScale();

  if (active) {
    std::string prefix = shortcutPrefix(false);
    if (!prefix.empty())
      addTip(toNSString(core::format(
        _("Press %sEnter to leave full-screen mode"), prefix.c_str())));
  } else {
    edgeScrollTimer.stop();
  }

  if (fullscreenSystemKeys) {
    if (active) {
      // Complain to the user if we won't have permission to grab keyboard
      if (keyboardGrabAllowed(true))
        grabKeyboard();
    } else {
      ungrabKeyboard();
    }
  }

  remoteResize();
}

void SessionWindow::screensChanged()
{
  if (!multiMonitor)
    return;

  // Nothing left to cover?
  if (fullScreenMonitors().empty())
    leaveMultiMonitor();
  else
    enterMultiMonitor(fullScreenMonitors());
}

void SessionWindow::edgeScroll(core::Timer* t)
{
  NSClipView* clip = scrollView.contentView;
  NSRect bounds, document;
  NSPoint pos, origin;

  if (!isFullScreen())
    return;

  bounds = clip.bounds;
  document = view.frame;
  origin = bounds.origin;

  pos = [clip convertPoint:window.mouseLocationOutsideOfEventStream
                  fromView:nil];
  pos.x = MAX(0, MIN(pos.x - NSMinX(bounds), NSWidth(bounds)));
  pos.y = MAX(0, MIN(pos.y - NSMinY(bounds), NSHeight(bounds)));

  // Returns how much to move, given a position and the full size
  auto speed = [](double p, double size) {
    double edge = size / EDGE_SCROLL_SIZE;
    if (p < edge)
      return -EDGE_SCROLL_SPEED * (1 - p / edge);
    if (p > size - edge)
      return EDGE_SCROLL_SPEED * (1 - (size - p) / edge);
    return 0.0;
  };

  if (NSWidth(document) > NSWidth(bounds))
    origin.x += speed(pos.x, NSWidth(bounds));
  if (NSHeight(document) > NSHeight(bounds))
    origin.y += speed(pos.y, NSHeight(bounds));

  bounds.origin = origin;
  bounds = [clip constrainBoundsRect:bounds];
  if (NSEqualPoints(bounds.origin, clip.bounds.origin))
    return;

  [clip scrollToPoint:bounds.origin];
  [scrollView reflectScrolledClipView:clip];

  t->repeat();
}

/////////////////////////////// Actions ////////////////////////////////

void SessionWindow::minimize()
{
  // Full screen windows cannot be minimized
  if (isFullScreen())
    setFullScreen(false);
  if (!changingFullScreen)
    [window miniaturize:nil];
}

void SessionWindow::resizeToSession()
{
  fitWindow();
}

void SessionWindow::setZoom(double percent)
{
  if (zoom.setPercent(percent))
    zoomChanged();
}

void SessionWindow::setZoomFit()
{
  zoom.setParam("Fit");
  zoomChanged();
}

void SessionWindow::zoomChanged()
{
  updateScale();
  remember_zoom();
}

void SessionWindow::stepZoom(int direction)
{
  const int count = sizeof(ZOOM_STEPS) / sizeof(*ZOOM_STEPS);
  double current = currentZoom();

  // Always go to the next one, even if we're between two of them
  if (direction > 0) {
    for (int i = 0; i < count; i++) {
      if (ZOOM_STEPS[i] > current + 0.01) {
        setZoom(ZOOM_STEPS[i]);
        return;
      }
    }
  } else {
    for (int i = count - 1; i >= 0; i--) {
      if (ZOOM_STEPS[i] < current - 0.01) {
        setZoom(ZOOM_STEPS[i]);
        return;
      }
    }
  }
}

void SessionWindow::askZoom()
{
  NSAlert* alert = [[NSAlert alloc] init];
  NSTextField* field;
  SessionWindowDelegate* owner = delegate;

  alert.messageText = toNSString(_("Custom zoom"));
  alert.informativeText = toNSString(core::format(
    _("Physical pixels for each remote pixel, from %d to %d percent."),
    ZoomParameter::MIN, ZoomParameter::MAX));
  [alert addButtonWithTitle:toNSString(_("OK"))];
  [alert addButtonWithTitle:toNSString(_("Cancel"))].keyEquivalent = @"\e";

  field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 100, 24)];
  field.stringValue = [NSString stringWithFormat:@"%g",
                       round(currentZoom() * 100) / 100];
  field.accessibilityLabel = alert.messageText;
  alert.accessoryView = field;
  alert.window.initialFirstResponder = field;

  [alert beginSheetModalForWindow:window
                completionHandler:^(NSModalResponse response) {
    // We might be gone by now
    if ((response != NSAlertFirstButtonReturn) || (owner.owner == nullptr))
      return;
    if (zoom.setParam([field.stringValue
          stringByReplacingOccurrencesOfString:@","
                                    withString:@"."].UTF8String))
      owner.owner->zoomChanged();
    else
      NSBeep();
  }];
}

void SessionWindow::toggleMenuKey(bool alt)
{
  bool& state = alt ? menuAltKey : menuCtrlKey;
  int code = alt ? FAKE_ALT_KEY_CODE : FAKE_CTRL_KEY_CODE;

  state = !state;
  if (state)
    sendKeyPress(code, alt ? 0x38 : 0x1d, alt ? ALT_KEY_SYM : XK_Control_L);
  else
    sendKeyRelease(code);
}

void SessionWindow::sendCtrlAltDel()
{
  sendKeyPress(FAKE_CTRL_KEY_CODE, 0x1d, XK_Control_L);
  sendKeyPress(FAKE_ALT_KEY_CODE, 0x38, ALT_KEY_SYM);
  sendKeyPress(FAKE_DEL_KEY_CODE, 0xd3, XK_Delete);

  sendKeyRelease(FAKE_DEL_KEY_CODE);
  sendKeyRelease(FAKE_ALT_KEY_CODE);
  sendKeyRelease(FAKE_CTRL_KEY_CODE);

  menuCtrlKey = menuAltKey = false;
}

void SessionWindow::refresh()
{
  try {
    cc->refreshFramebuffer();
  } catch (std::exception& e) {
    vlog.error("%s", e.what());
    abort_connection_with_unexpected_error(e);
  }
}

void SessionWindow::showInfo()
{
  NSAlert* alert = [[NSAlert alloc] init];

  alert.messageText = toNSString(_("VNC connection info"));
  alert.informativeText = toNSString(cc->connectionInfo());
  // A sheet lets the session continue in the background
  [alert beginSheetModalForWindow:window completionHandler:nil];
}

void SessionWindow::popupContextMenu()
{
  NSMenu* menu = [[NSMenu alloc] init];

  addSessionMenuItems(menu, true);

  // Menus have their own event loop, so get back to the normal one first
  CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopDefaultMode, ^{
    [menu popUpMenuPositioningItem:nil atLocation:NSEvent.mouseLocation
                            inView:nil];
  });
  CFRunLoopWakeUp(CFRunLoopGetMain());
}

//////////////////////////////// Tips //////////////////////////////////

void SessionWindow::addTip(NSString* text)
{
  [tips addObject:text];
  if ((currentTip == nil) && !tipTimer.isStarted())
    tipTimer.start(500);
}

void SessionWindow::showNextTip(core::Timer* /*t*/)
{
  TipView* tip;
  NSSize size;

  if (currentTip != nil) {
    NSView* old = currentTip;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* context) {
      context.duration = 0.5;
      old.animator.alphaValue = 0;
    } completionHandler:^{
      [old removeFromSuperview];
    }];
    currentTip = nil;
    if (tips.count > 0)
      tipTimer.start(1000);
    return;
  }

  if (tips.count == 0)
    return;

  tip = [TipView labelWithString:tips.firstObject];
  [tips removeObjectAtIndex:0];
  tip.font = [NSFont systemFontOfSize:16];
  tip.textColor = NSColor.whiteColor;
  tip.alignment = NSTextAlignmentCenter;
  tip.wantsLayer = YES;
  tip.layer.backgroundColor = [NSColor colorWithSRGBRed:0.25 green:0.25
                                                   blue:0.25 alpha:0.8].CGColor;
  tip.layer.cornerRadius = 8;
  size = tip.fittingSize;
  size.width += 40;
  tip.frame = NSMakeRect(floor((NSWidth(scrollView.frame) - size.width) / 2),
                         50, size.width, size.height);
  tip.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin |
                         NSViewMaxYMargin;
  tip.alphaValue = 0;
  [scrollView addSubview:tip positioned:NSWindowAbove relativeTo:nil];
  tip.animator.alphaValue = 1;

  currentTip = tip;
  tipTimer.start(3500);
}

/////////////////////////////// Cursor /////////////////////////////////

void SessionWindow::setCursor()
{
  updateCursor();
}

void SessionWindow::updateCursor()
{
  static const uint8_t DOT[] = "wwwww" "wbbbw" "wbbbw" "wbbbw" "wwwww";

  std::vector<uint8_t> dot, premultiplied;
  const uint8_t* data;
  core::Point hotspot;
  int width, height, outWidth, outHeight, align;
  double factor;
  bool blank;
  NSBitmapImageRep* rep;
  NSImage* image;

  if (viewOnly) {
    [view setRemoteCursor:nil];
    return;
  }

  width = cc->server.cursor().width();
  height = cc->server.cursor().height();
  hotspot = cc->server.cursor().hotspot();
  data = cc->server.cursor().getBuffer();

  blank = true;
  for (int i = 0; i < width * height; i++) {
    if (data[i*4 + 3] != 0) {
      blank = false;
      break;
    }
  }

  // Follow the session, but don't let it get too small to see
  factor = MAX(scale.backingPerPixel(), 1.0);

  if (blank && alwaysCursor) {
    if (cursorType == "system") {
      [view setRemoteCursor:nil];
      return;
    }
    for (int i = 0; i < 25; i++)
      dot.insert(dot.end(), { (uint8_t)(DOT[i] == 'w' ? 255 : 0),
                              (uint8_t)(DOT[i] == 'w' ? 255 : 0),
                              (uint8_t)(DOT[i] == 'w' ? 255 : 0), 255 });
    data = dot.data();
    width = height = 5;
    hotspot = core::Point(2, 2);
    // This should have a sensible size regardless of zoom
    factor = round(scale.backingPerPoint());
  } else if (blank) {
    dot.assign(4, 0);
    data = dot.data();
    width = height = 1;
    hotspot = core::Point(0, 0);
  }

  // Colours have to be weighted by how visible they are when mixed
  premultiplied.assign(data, data + width * height * 4);
  for (int i = 0; i < width * height; i++) {
    uint8_t* p = &premultiplied[i * 4];
    for (int c = 0; c < 3; c++)
      p[c] = (p[c] * p[3] + 127) / 255;
  }

  // Do any scaling here so that it is sharp, and make sure it ends up as
  // a whole number of points as AppKit might otherwise resample it
  Scaler scaler(factor, width, height);
  align = lround(scale.backingPerPoint());
  outWidth = (scaler.width() + align - 1) / align * align;
  outHeight = (scaler.height() + align - 1) / align * align;

  rep = [[NSBitmapImageRep alloc]
    initWithBitmapDataPlanes:nullptr pixelsWide:outWidth pixelsHigh:outHeight
               bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
              colorSpaceName:NSDeviceRGBColorSpace
                 bytesPerRow:outWidth * 4 bitsPerPixel:32];
  memset(rep.bitmapData, 0, outWidth * outHeight * 4);
  scaler.scale(premultiplied.data(), width * 4,
               rep.bitmapData, outWidth * 4,
               core::Rect(0, 0, scaler.width(), scaler.height()), false);

  rep.size = NSMakeSize(outWidth / scale.backingPerPoint(),
                        outHeight / scale.backingPerPoint());
  image = [[NSImage alloc] initWithSize:rep.size];
  [image addRepresentation:rep];

  [view setRemoteCursor:[[NSCursor alloc]
    initWithImage:image
          hotSpot:NSMakePoint(hotspot.x * factor / scale.backingPerPoint(),
                              hotspot.y * factor / scale.backingPerPoint())]];
}

void SessionWindow::setCursorPos(const core::Point& pos)
{
  NSPoint point;

  // Only if we have complete control
  if (!keyboardGrabbed || !window.keyWindow)
    return;
  if (!NSMouseInRect([view convertPoint:
                        window.mouseLocationOutsideOfEventStream fromView:nil],
                     view.visibleRect, view.flipped))
    return;

  // Aim for the middle of the pixel to avoid any rounding issues
  point = NSMakePoint(scale.toPoints(pos.x) + scale.toPoints(1) / 2,
                      scale.toPoints(pos.y) + scale.toPoints(1) / 2);
  point = [window convertPointToScreen:[view convertPoint:point toView:nil]];
  CGWarpMouseCursorPosition(
    CGPointMake(point.x, NSMaxY(NSScreen.screens[0].frame) - point.y));
}

////////////////////////////// Clipboard ///////////////////////////////

void SessionWindow::announceClipboard(bool available)
{
  try {
    cc->announceClipboard(available);
  } catch (std::exception& e) {
    vlog.error("%s", e.what());
    abort_connection_with_unexpected_error(e);
  }
}

void SessionWindow::checkClipboard(core::Timer* t)
{
  NSPasteboard* pasteboard = NSPasteboard.generalPasteboard;

  t->repeat();

  if (pasteboard.changeCount == clipboardCount)
    return;
  clipboardCount = pasteboard.changeCount;

  if (viewOnly || !sendClipboard)
    return;

  // Only look at the types here, as reading the contents can cause a
  // system prompt
  if ([pasteboard availableTypeFromArray:@[NSPasteboardTypeString]] == nil) {
    vlog.debug("Got non-plain text in local clipboard, ignoring.");
    // Reset the state as if we don't have any clipboard data at all
    pendingClientClipboard = false;
    announceClipboard(false);
    return;
  }

  if (!window.keyWindow) {
    vlog.debug("Local clipboard changed whilst not focused, will notify server later");
    pendingClientClipboard = true;
    // Clear any older client clipboard from the server
    announceClipboard(false);
    return;
  }

  vlog.debug("Local clipboard changed, notifying server");
  announceClipboard(true);
}

void SessionWindow::handleClipboardRequest()
{
  NSString* text;
  std::string filtered;

  if (viewOnly)
    return;

  text = [NSPasteboard.generalPasteboard
    stringForType:NSPasteboardTypeString];
  if (text.UTF8String == nullptr) {
    announceClipboard(false);
    return;
  }

  filtered = core::convertLF(text.UTF8String, strlen(text.UTF8String));

  vlog.debug("Sending clipboard data (%d bytes)", (int)filtered.size());

  try {
    cc->sendClipboardData(filtered.c_str());
  } catch (std::exception& e) {
    vlog.error("%s", e.what());
    abort_connection_with_unexpected_error(e);
  }
}

void SessionWindow::handleClipboardAnnounce(bool available)
{
  if (viewOnly || !acceptClipboard)
    return;

  if (!available) {
    vlog.debug("Clipboard is no longer available on server");
    return;
  }

  if (!window.keyWindow) {
    vlog.debug("Got notification of new clipboard on server whilst not focused, ignoring");
    return;
  }

  pendingClientClipboard = false;

  vlog.debug("Got notification of new clipboard on server, requesting data");
  cc->requestClipboard();
}

void SessionWindow::handleClipboardData(const char* data)
{
  NSPasteboard* pasteboard = NSPasteboard.generalPasteboard;

  if (!window.keyWindow)
    return;

  vlog.debug("Got clipboard data (%d bytes)", (int)strlen(data));

  [pasteboard clearContents];
  [pasteboard setString:toNSString(data) forType:NSPasteboardTypeString];
  // Don't send this right back
  clipboardCount = pasteboard.changeCount;
}

/////////////////////// Shortcuts and grabbing /////////////////////////

void SessionWindow::updateShortcuts()
{
  unsigned mask;

  mask = 0;
  for (core::EnumListEntry key : shortcutModifiers)
    mask |= ShortcutHandler::parseModifier(key.getValueStr().c_str());
  shortcutHandler.setModifiers(mask);
}

void SessionWindow::grabKeyboard()
{
  if (keyboardGrabbed || !window.keyWindow)
    return;

  if (!grabSystemKeyboard()) {
    vlog.error(_("Failure grabbing control of the keyboard"));
    addTip(toNSString(_("Failure grabbing control of the keyboard")));
    return;
  }

  keyboardGrabbed = true;
  updateCaption();

  std::string prefix = shortcutPrefix(true);
  if (!prefix.empty())
    addTip(toNSString(core::format(
      _("Press %s to release keyboard control from the session"),
      prefix.c_str())));
}

void SessionWindow::ungrabKeyboard()
{
  if (!keyboardGrabbed)
    return;

  keyboardGrabbed = false;
  ungrabSystemKeyboard();
  updateCaption();
}

bool SessionWindow::handleShortcut(int systemKeyCode, uint32_t keyCode,
                                   uint32_t keySym)
{
  ShortcutHandler::KeyAction action;

  action = shortcutHandler.handleKeyPress(systemKeyCode, keySym);

  if (action == ShortcutHandler::KeyIgnore) {
    vlog.debug("Ignoring key press %d => 0x%02x (0x%04x)",
               systemKeyCode, keyCode, keySym);
    return true;
  }

  if (action != ShortcutHandler::KeyShortcut)
    return false;

  // Modifiers can change the KeySym that's been resolved, so we need to
  // check all possible KeySyms for this physical key, not just the
  // current one
  keySym = 0;
  for (uint32_t candidate : keyboard->translateToKeySyms(systemKeyCode)) {
    switch (candidate) {
    case XK_space:
    case XK_G:
    case XK_g:
    case XK_M:
    case XK_m:
    case XK_KP_Enter:
    case XK_Return:
      keySym = candidate;
      break;
    }
    if (keySym != 0)
      break;
  }

  vlog.debug("Detected shortcut %d => 0x%02x (0x%04x)",
             systemKeyCode, keyCode, keySym);

  // Special case which we need to handle first
  if (keySym == XK_space) {
    // If another shortcut has already fired, then we're too late as
    // we've already released the modifier keys
    if (!shortcutActive) {
      shortcutBypass = true;
      shortcutHandler.reset();
    }
    return true;
  }

  shortcutActive = true;

  // The remote session won't see any more keys, so release the ones
  // currently down
  releaseKeys();

  switch (keySym) {
  case XK_G:
  case XK_g:
    grabKeyboard();
    break;
  case XK_M:
  case XK_m:
    popupContextMenu();
    break;
  case XK_KP_Enter:
  case XK_Return:
    setFullScreen(!isFullScreen());
    break;
  default:
    // Unknown/Unused keyboard shortcut
    break;
  }

  return true;
}

////////////////////////////// Pointer /////////////////////////////////

void SessionWindow::viewPointerEvent(const core::Point& pos,
                                     uint16_t buttonMask)
{
  if (isFullScreen() && !edgeScrollTimer.isStarted())
    edgeScrollTimer.start(EDGE_SCROLL_INTERVAL);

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
    return [@"f09=-" containsString:key];
  // Plus often requires shift
  if (flags == (NSEventModifierFlagCommand | NSEventModifierFlagControl |
                NSEventModifierFlagShift))
    return [key isEqualToString:@"+"];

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

  // The user wants the session to have everything when grabbed
  if (!keyboardGrabbed && isLocalShortcut(event))
    return false;

  return keyboard->handleEvent(raw);
}

void SessionWindow::handleKeyPress(int systemKeyCode,
                                   uint32_t keyCode, uint32_t keySym)
{
  pressedKeys.insert(systemKeyCode);

  if (!shortcutBypass && handleShortcut(systemKeyCode, keyCode, keySym))
    return;

  sendKeyPress(systemKeyCode, keyCode, keySym);
}

void SessionWindow::handleKeyRelease(int systemKeyCode)
{
  pressedKeys.erase(systemKeyCode);

  if (pressedKeys.empty())
    shortcutActive = false;

  if (!shortcutBypass) {
    ShortcutHandler::KeyAction action;

    action = shortcutHandler.handleKeyRelease(systemKeyCode);

    if ((action == ShortcutHandler::KeyIgnore) ||
        (action == ShortcutHandler::KeyShortcut))
      return;

    if (action == ShortcutHandler::KeyUnarm) {
      vlog.debug("Detected shortcut to release grab");
      releaseKeys();
      ungrabKeyboard();
      return;
    }
  }

  if (pressedKeys.empty())
    shortcutBypass = false;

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

void SessionWindow::releaseKeys()
{
  try {
    cc->releaseAllKeys();
  } catch (std::exception& e) {
    vlog.error("%s", e.what());
    abort_connection_with_unexpected_error(e);
  }
}

void SessionWindow::resetKeyboard()
{
  releaseKeys();

  keyboard->reset();

  shortcutHandler.reset();
  shortcutBypass = false;
  shortcutActive = false;
  pressedKeys.clear();
}

void SessionWindow::windowBecameKey()
{
  if (pendingClientClipboard) {
    vlog.debug("Focus regained after local clipboard change, notifying server");
    pendingClientClipboard = false;
    announceClipboard(true);
  }

  // We may have gotten our lock keys out of sync with the server
  // whilst we didn't have focus. Try to sort this out.
  pushLEDState();

  // Resend Ctrl/Alt if needed
  if (menuCtrlKey)
    sendKeyPress(FAKE_CTRL_KEY_CODE, 0x1d, XK_Control_L);
  if (menuAltKey)
    sendKeyPress(FAKE_ALT_KEY_CODE, 0x38, ALT_KEY_SYM);

  if (fullscreenSystemKeys && isFullScreen())
    grabKeyboard();
}

void SessionWindow::windowResignedKey()
{
  ungrabKeyboard();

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
