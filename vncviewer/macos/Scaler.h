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

// Scales 32 bit pixels by any factor, straight to physical pixels.
//
// Every output pixel is the average of the area it covers in the source,
// which gives as sharp edges as possible without any ringing. It also
// means that whole factors give an exact copy of each pixel, and that all
// pixels are included when making things smaller.
//
// An output pixel only depends on the source, and never on what else is
// being scaled at the same time, so partial updates are always identical
// to a complete one.

#ifndef __SCALER_H__
#define __SCALER_H__

#include <stddef.h>
#include <stdint.h>

#include <vector>

#include <core/Rect.h>

class Scaler {
public:
  Scaler(double factor=1.0, int width=0, int height=0);

  // Size of the entire source, once scaled
  int width() const { return x.size; }
  int height() const { return y.size; }

  // The size something ends up as
  static int scaledSize(double factor, int size);

  // Everything that is affected by an area of the source
  core::Rect affected(const core::Rect& r) const;

  // Scales just what is needed for an area of the output. The source is
  // the start of the entire source, and the destination is where the top
  // left corner of the area should end up. Strides are in bytes. The
  // fourth byte is ignored and set to 0xff if the output is opaque.
  void scale(const uint8_t* src, size_t srcStride,
             uint8_t* dst, size_t dstStride,
             const core::Rect& r, bool opaque=true) const;

  struct Axis {
    void init(double scale, int sourceSize);
    void affected(int start, int end, int* outStart, int* outEnd) const;

    int source;
    int size;
    // Number of source pixels used for each output pixel
    int taps;
    std::vector<int> first;
    // These always add up to 256
    std::vector<uint16_t> weights;
  };

  // For those that want to do the calculations somewhere else
  const Axis& horizontal() const { return x; }
  const Axis& vertical() const { return y; }

private:

  void scaleBand(const uint8_t* src, size_t srcStride,
                 uint8_t* dst, size_t dstStride,
                 const core::Rect& r, bool opaque) const;
  void scaleRow(const uint32_t* src, uint16_t* dst,
                int start, int end) const;

private:
  double factor;
  Axis x, y;
};

#endif
