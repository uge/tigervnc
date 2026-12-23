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

@interface SessionWindowDelegate : NSObject <NSWindowDelegate>
@property SessionWindow* owner;
@end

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

  // Something has changed in the settings
  void handleOptions();

  // Window events
  void windowBecameKey();
  void windowResignedKey();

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

  // Returns true if the event was for the session
  bool handleKeyEvent(NSEvent* event);
  void sendKeyPress(int systemKeyCode,
                    uint32_t keyCode, uint32_t keySym);
  void sendKeyRelease(int systemKeyCode);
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
};

#endif
