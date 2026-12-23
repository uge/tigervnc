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

#ifndef __SESSIONWINDOW_H__
#define __SESSIONWINDOW_H__

#import <Cocoa/Cocoa.h>

#include <set>

#include <sys/time.h>

#include <core/Timer.h>

#include "../EmulateMB.h"
#include "../Keyboard.h"
#include "../ShortcutHandler.h"
#include "RemoteView.h"

class CConn;
class Framebuffer;
class SessionWindow;

// This also handles all menu actions that are for the session
@interface SessionWindowDelegate : NSObject <NSWindowDelegate,
                                             NSMenuItemValidation>
@property SessionWindow* owner;
@end

// Adds the menu entries that are for the current session
void addSessionMenuItems(NSMenu* menu, bool contextMenu);
void addZoomMenuItems(NSMenu* menu, bool contextMenu);

// The window for an established session

class SessionWindow : protected EmulateMB, protected KeyboardHandler,
                      protected RemoteViewHandler {
public:
  // The size is the size of the session, in remote pixels
  SessionWindow(int width, int height, CConn* cc);
  ~SessionWindow();

  const rfb::PixelFormat& getPreferredPF();

  // Changes to the session
  void updateWindow();
  void updateCaption();
  void resizeFramebuffer(int width, int height);
  void setLEDState(unsigned state);
  void setDesktopSizeDone(unsigned result);
  void setCursor();
  void setCursorPos(const core::Point& pos);

  void handleClipboardRequest();
  void handleClipboardAnnounce(bool available);
  void handleClipboardData(const char* data);

  // Something has changed in the settings
  void handleOptions();

  // Window events
  void windowBecameKey();
  void windowResignedKey();
  void windowResized();
  void windowWillChangeFullScreen();
  void windowChangedFullScreen(bool success);
  void screensChanged();

  // Actions
  bool isFullScreen();
  void setFullScreen(bool enable);
  void minimize();
  void resizeToSession();
  void setZoom(double percent);
  void setZoomFit();
  void stepZoom(int direction);
  void askZoom();
  void zoomChanged();
  double currentZoom() { return scale.backingPerPixel() * 100; }
  void toggleMenuKey(bool alt);
  bool isMenuKeyDown(bool alt) { return alt ? menuAltKey : menuCtrlKey; }
  void sendCtrlAltDel();
  void refresh();
  void showInfo();

  NSWindow* getWindow() { return window; }

protected:
  // RemoteViewHandler
  void viewPointerEvent(const core::Point& pos,
                        uint16_t buttonMask) override;
  void viewBackingChanged() override;

  // EmulateMB
  void sendPointerEvent(const core::Point& pos,
                        uint16_t buttonMask) override;

  // KeyboardHandler
  void handleKeyPress(int systemKeyCode,
                      uint32_t keyCode, uint32_t keySym) override;
  void handleKeyRelease(int systemKeyCode) override;

private:
  void updateScale();
  void updateCursor();
  void updateShortcuts();
  void fitWindow();

  void remoteResize();
  void resizeTimeout(core::Timer* t);

  std::set<int> fullScreenMonitors();
  void enterMultiMonitor(const std::set<int>& monitors);
  void leaveMultiMonitor();

  void edgeScroll(core::Timer* t);

  void grabKeyboard();
  void ungrabKeyboard();
  void popupContextMenu();
  // Returns true if the key was handled
  bool handleShortcut(int systemKeyCode, uint32_t keyCode,
                      uint32_t keySym);

  void checkClipboard(core::Timer* t);
  void announceClipboard(bool available);

  void addTip(NSString* text);
  void showNextTip(core::Timer* t);

  // Returns true if the event was for the session
  bool handleKeyEvent(NSEvent* event);
  void sendKeyPress(int systemKeyCode,
                    uint32_t keyCode, uint32_t keySym);
  void sendKeyRelease(int systemKeyCode);
  void releaseKeys();
  void resetKeyboard();
  void pushLEDState();

  void flushPointer(core::Timer* t);

private:
  CConn* cc;

  NSWindow* window;
  NSScrollView* scrollView;
  RemoteView* view;
  SessionWindowDelegate* delegate;
  id keyMonitor;

  // Owned by the connection
  Framebuffer* framebuffer;
  PixelScale scale;

  Keyboard* keyboard;
  std::set<int> pressedKeys;
  bool firstLEDState;

  core::Point lastPointerPos;
  uint16_t lastButtonMask;
  core::MethodTimer<SessionWindow> pointerTimer;

  bool menuCtrlKey, menuAltKey;
  ShortcutHandler shortcutHandler;
  bool shortcutBypass, shortcutActive;
  bool keyboardGrabbed;

  bool firstUpdate;
  bool pendingRemoteResize;
  bool sentDesktopSize;
  struct timeval lastResize;
  core::MethodTimer<SessionWindow> resizeTimer;

  // On our way in to, or out of, full screen
  bool changingFullScreen;
  // Our own full screen, as the one in macOS is limited to one monitor
  bool multiMonitor;
  NSRect savedFrame;
  NSWindowStyleMask savedStyle;

  core::MethodTimer<SessionWindow> edgeScrollTimer;

  NSInteger clipboardCount;
  bool pendingClientClipboard;
  core::MethodTimer<SessionWindow> clipboardTimer;

  NSMutableArray<NSString*>* tips;
  NSView* currentTip;
  core::MethodTimer<SessionWindow> tipTimer;
};

#endif
