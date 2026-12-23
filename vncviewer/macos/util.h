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

#ifndef __MACOS_UTIL_H__
#define __MACOS_UTIL_H__

#include <string>

#import <Foundation/Foundation.h>

// Never returns nil, even for things that aren't valid UTF-8
static inline NSString* toNSString(const char* str)
{
  NSString* ret = [NSString stringWithUTF8String:str];
  if (ret == nil)
    ret = [NSString stringWithCString:str
                             encoding:NSISOLatin1StringEncoding];
  return ret ? ret : @"";
}

static inline NSString* toNSString(const std::string& text)
{
  return toNSString(text.c_str());
}

#endif
