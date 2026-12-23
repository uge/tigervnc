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

#ifndef __REMOTEVIEW_H__
#define __REMOTEVIEW_H__

#import <Cocoa/Cocoa.h>

#include <core/Region.h>

#include "PixelScale.h"

class Framebuffer;

// Everything that happens in the view that the session needs to know
class RemoteViewHandler {
public:
  virtual void viewPointerEvent(const core::Point& pos,
                                uint16_t buttonMask) = 0;
  virtual void viewBackingChanged() = 0;
};

// Shows a framebuffer, at the exact scale given by a PixelScale. All
// coordinates in this interface are in remote pixels.
@interface RemoteView : NSView

- (instancetype)initWithHandler:(RemoteViewHandler*)handler;

// The view will not take ownership, and must be told before it is gone
- (void)setFramebuffer:(Framebuffer*)framebuffer;
- (void)setScale:(const PixelScale&)scale;

// Get new contents from the framebuffer
- (void)updateContents;

// No cursor means the normal system one
- (void)setRemoteCursor:(NSCursor*)cursor;

@property (readonly) uint16_t buttonMask;

@end

// Keeps things centered and aligned to the pixels of the display
@interface CenteringClipView : NSClipView
@end

#endif
