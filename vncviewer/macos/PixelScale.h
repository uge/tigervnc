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
// The zoom is the number of backing pixels used for each remote pixel, and
// it can be any fraction. All conversions between these should be done by
// this class.

#ifndef __PIXELSCALE_H__
#define __PIXELSCALE_H__

#include <math.h>

#include <algorithm>

#include <core/Rect.h>

#include "Scaler.h"

class PixelScale {
public:
  PixelScale(double zoom_=1.0, double backing_=1.0)
    : zoom(zoom_ > 0.0 ? zoom_ : 1.0),
      backing(backing_ < 1.0 ? 1.0 : backing_) {}

  bool operator==(const PixelScale& o) const {
    return zoom == o.zoom && backing == o.backing;
  }
  bool operator!=(const PixelScale& o) const { return !(*this == o); }

  double backingPerPoint() const { return backing; }
  double backingPerPixel() const { return zoom; }

  // The zoom that makes a session as large as possible in an area
  static double fit(double width, double height, double backing_,
                    int sessionWidth, int sessionHeight) {
    return std::min(std::max(width * backing_, 1.0) / sessionWidth,
                    std::max(height * backing_, 1.0) / sessionHeight);
  }

  // Exact position of a remote pixel, which can be a part of a point
  double toPoints(double pixels) const { return pixels * zoom / backing; }

  // Size of the entire session. This is always a whole number of backing
  // pixels, but not always a whole number of points.
  double sizeInPoints(int pixels) const {
    return Scaler::scaledSize(zoom, pixels) / backing;
  }

  // Whole points needed to fit a number of pixels, e.g. for windows
  int toWholePoints(int pixels) const {
    return (int)ceil(sizeInPoints(pixels));
  }

  // Whole pixels that fit in a size
  int toPixels(double points) const {
    int available = (int)floor(points * backing + 1e-6);
    int pixels = (int)floor((available + 0.5) / zoom);
    while ((pixels > 0) && (Scaler::scaledSize(zoom, pixels) > available))
      pixels--;
    return pixels;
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
    int px = (int)floor(x * backing / zoom + 1e-6);
    int py = (int)floor(y * backing / zoom + 1e-6);
    return core::Point(std::max(0, std::min(px, width - 1)),
                       std::max(0, std::min(py, height - 1)));
  }

  // Aligns a position to a backing pixel
  double align(double points) const {
    return round(points * backing) / backing;
  }

private:
  double zoom;
  double backing;
};

#endif
