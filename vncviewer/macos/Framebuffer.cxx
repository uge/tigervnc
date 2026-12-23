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

#include "Framebuffer.h"

// This must match the format used for the surfaces in RemoteView
static const rfb::PixelFormat bgrx(32, 24, false, true,
                                   255, 255, 255, 16, 8, 0);

Framebuffer::Framebuffer(int width, int height)
  : FullFramePixelBuffer(bgrx, 0, 0, nullptr, 0),
    pixels((size_t)width * height * 4)
{
  setBuffer(width, height, pixels.data(), width);
  damage.reset(getRect());
}

void Framebuffer::commitBufferRW(const core::Rect& r)
{
  FullFramePixelBuffer::commitBufferRW(r);
  std::lock_guard<std::mutex> lock(mutex);
  damage.assign_union(r);
}

void Framebuffer::getDamage(core::Region* region)
{
  std::lock_guard<std::mutex> lock(mutex);
  region->assign_union(damage);
  damage.clear();
}
