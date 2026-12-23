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

#ifndef __RENDERER_H__
#define __RENDERER_H__

#import <QuartzCore/QuartzCore.h>

#include <memory>

#include <core/Region.h>

class Framebuffer;
class Scaler;

// Gets the framebuffer, properly scaled, in to a layer. All methods must be
// called from the main thread. The result has to be the same for every
// renderer, down to the last bit.

class Renderer {
public:
  virtual ~Renderer() {}

  // The layer is positioned by the renderer when drawing
  virtual CALayer* layer() = 0;

  // What to draw. Neither is copied, so this must be called again if they
  // change. Everything will be redrawn the next time.
  virtual void setSource(Framebuffer* framebuffer, const Scaler* scaler) = 0;

  // The colour space of the display. Session colours are never converted.
  virtual void setColorSpace(CGColorSpaceRef space) = 0;

  // Bring the layer up to date. The damage is what has changed in the
  // framebuffer since the last call, no matter how that one went.
  //
  // Visible is the area to draw, in backing pixels, and the frame is where
  // that is in the parent layer.
  enum Result {
    Done,
    // Previous drawing hasn't finished, try again on the next refresh
    Busy,
    // This renderer can no longer be used
    Failed,
  };
  virtual Result draw(const core::Region& damage, const core::Rect& visible,
                      CGRect frame, double backing) = 0;

  // Something went wrong after draw() returned
  virtual bool failed() { return false; }

  // Nothing has happened for a while, so free what isn't needed
  virtual void trim() {}
};

std::unique_ptr<Renderer> createCpuRenderer();

// Returns nullptr if Metal cannot be used
std::unique_ptr<Renderer> createMetalRenderer();

#endif
