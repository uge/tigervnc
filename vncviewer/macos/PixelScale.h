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

// There are three different coordinate systems involved in getting the
// session on to the screen:
//
//  * Remote pixels:  What the server uses
//  * Points:         What AppKit uses for all layout and events
//  * Backing pixels: The physical pixels of the (possibly scaled) display
//
// All conversions between them should be done by this class.

#ifndef __PIXELSCALE_H__
#define __PIXELSCALE_H__

#include <math.h>

#include <algorithm>

#include <core/Rect.h>

class PixelScale {
public:
  enum Mode {
    Native, // One remote pixel is one backing pixel
    Double, // One remote pixel is one point
  };

  PixelScale(Mode mode_=Native, double backing_=1.0)
    : mode(mode_), backing(backing_ < 1.0 ? 1.0 : backing_) {}

  bool operator==(const PixelScale& o) const {
    return mode == o.mode && backing == o.backing;
  }
  bool operator!=(const PixelScale& o) const { return !(*this == o); }

  double backingPerPoint() const { return backing; }
  double pixelsPerPoint() const { return mode == Native ? backing : 1.0; }
  double backingPerPixel() const { return backing / pixelsPerPoint(); }

  // Exact size/position. This is always on a backing pixel boundary, but
  // not always a whole number of points.
  double toPoints(double pixels) const { return pixels / pixelsPerPoint(); }

  // Whole points needed to fit a number of pixels, e.g. for windows
  int toWholePoints(int pixels) const { return (int)ceil(toPoints(pixels)); }

  // Whole pixels that fit in a size
  int toPixels(double points) const {
    return (int)floor(points * pixelsPerPoint() + 1e-6);
  }

  // The size of session to request for an area of the given size. An area
  // that is as small as it can be for the current session is considered
  // to already match, or we'd get endless resizes for odd sizes.
  int sessionSize(double points, int currentPixels) const {
    if (points == toWholePoints(currentPixels))
      return currentPixels;
    return std::max(1, toPixels(points));
  }

  // The remote pixel that is found at a position, limited to the session
  core::Point pixelAt(double x, double y, int width, int height) const {
    int px = (int)floor(x * pixelsPerPoint());
    int py = (int)floor(y * pixelsPerPoint());
    return core::Point(std::max(0, std::min(px, width - 1)),
                       std::max(0, std::min(py, height - 1)));
  }

  // Aligns a position to a backing pixel
  double align(double points) const {
    return round(points * backing) / backing;
  }

private:
  Mode mode;
  double backing;
};

#endif
