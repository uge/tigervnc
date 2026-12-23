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

#include <unistd.h>

#import <ApplicationServices/ApplicationServices.h>
#import <Cocoa/Cocoa.h>

#include "KeyboardGrab.h"

static CFMachPortRef eventTap;
static CFRunLoopSourceRef tapSource;

bool keyboardGrabAllowed(bool prompt)
{
  NSDictionary* options =
    @{ (__bridge id)kAXTrustedCheckOptionPrompt: @(prompt) };
  return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
}

static CGEventRef handleTap(CGEventTapProxy /*proxy*/, CGEventType type,
                            CGEventRef event, void* /*refcon*/)
{
  // The system disables taps it considers too slow
  if (type == kCGEventTapDisabledByTimeout) {
    if (eventTap != nullptr)
      CGEventTapEnable(eventTap, true);
    return event;
  }

  // We should just be getting these events, but just in case
  if ((type != kCGEventKeyDown) &&
      (type != kCGEventKeyUp) &&
      (type != kCGEventFlagsChanged))
    return event;

  // FIXME: macOS refuses to pass events on with the repeat flag set.
  //        Fortunately, we don't actually care about the flag.
  CGEventSetIntegerValueField(event, kCGKeyboardEventAutorepeat, 0);

  // Redirect the event to us, no matter the original target
  // (note that this will loop if kCGAnnotatedSessionEventTap is used)
  CGEventPostToPid(getpid(), event);

  // Stop delivery to original target
  return nullptr;
}

bool grabSystemKeyboard()
{
  CGEventMask mask;

  if (eventTap != nullptr)
    return true;

  if (!keyboardGrabAllowed(false))
    return false;

  mask = CGEventMaskBit(kCGEventKeyDown) |
         CGEventMaskBit(kCGEventKeyUp) |
         CGEventMaskBit(kCGEventFlagsChanged);

  // Cannot be kCGAnnotatedSessionEventTap as window manager intercepts
  // before that (e.g. Ctrl+Up)
  eventTap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap,
                              kCGEventTapOptionDefault, mask, handleTap,
                              nullptr);
  if (eventTap == nullptr)
    return false;

  tapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault,
                                            eventTap, 0);
  CFRunLoopAddSource(CFRunLoopGetMain(), tapSource,
                     kCFRunLoopCommonModes);

  return true;
}

void ungrabSystemKeyboard()
{
  if (eventTap == nullptr)
    return;

  // Need to explicitly disable the tap first, or we get a short delay
  // where all events are dropped
  CGEventTapEnable(eventTap, false);

  CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource,
                        kCFRunLoopCommonModes);
  CFRelease(tapSource);
  tapSource = nullptr;

  CFRelease(eventTap);
  eventTap = nullptr;
}
