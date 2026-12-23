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

#ifndef __FRAMEBUFFER_H__
#define __FRAMEBUFFER_H__

#include <mutex>
#include <vector>

#include <core/Region.h>
#include <rfb/PixelBuffer.h>

// The session's framebuffer, keeping track of what has changed

class Framebuffer : public rfb::FullFramePixelBuffer {
public:
  Framebuffer(int width, int height);

  // Can be called from any of the decoding threads
  void commitBufferRW(const core::Rect& r) override;

  // Adds everything that has changed since the last call
  void getDamage(core::Region* region);

private:
  std::vector<uint8_t> pixels;
  std::mutex mutex;
  core::Region damage;
};

#endif
