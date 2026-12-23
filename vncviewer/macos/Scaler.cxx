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

#include <math.h>
#include <string.h>

#include <algorithm>

#include <dispatch/dispatch.h>

#ifdef __ARM_NEON
#include <arm_neon.h>
#endif

#include "Scaler.h"

// Things smaller than this aren't worth involving more threads for
static const int PARALLEL_PIXELS = 256 * 1024;

int Scaler::scaledSize(double factor, int size)
{
  return std::max(1, (int)floor(size * factor + 0.5));
}

void Scaler::Axis::init(double scale, int sourceSize)
{
  // Avoid an extra, unused, pixel because of rounding errors
  const double epsilon = 1e-7;

  source = sourceSize;
  size = source > 0 ? scaledSize(scale, source) : 0;

  taps = 1;
  for (int i = 0; i < size; i++) {
    int from = floor(i / scale + epsilon);
    int to = ceil((i + 1) / scale - epsilon);
    taps = std::max(taps, std::min(to, source) - std::min(from, source - 1));
  }
  taps = std::min(taps, std::max(source, 1));

  first.resize(size);
  weights.assign(size * taps, 0);

  for (int i = 0; i < size; i++) {
    double start, end;
    int total, largest;
    uint16_t* w = &weights[i * taps];

    // The last pixel might be partially outside
    start = std::min(i / scale, source - epsilon * 2);
    end = std::min((i + 1) / scale, (double)source);

    // Don't let the filter read anything outside
    first[i] = std::min((int)floor(start + epsilon), source - taps);

    total = 0;
    largest = 0;
    for (int j = 0; j < taps; j++) {
      double covered = std::min(end, first[i] + j + 1.0) -
                       std::max(start, (double)(first[i] + j));
      w[j] = lround(std::max(covered, 0.0) / (end - start) * 256);
      total += w[j];
      if (w[j] > w[largest])
        largest = j;
    }
    w[largest] += 256 - total;
  }
}

void Scaler::Axis::affected(int start, int end,
                            int* outStart, int* outEnd) const
{
  // The source pixels never go backwards, so this can be found quickly
  *outStart = std::partition_point(first.begin(), first.end(),
    [&](const int& f) { return f + taps <= start; }) - first.begin();
  *outEnd = std::partition_point(first.begin(), first.end(),
    [&](const int& f) { return f < end; }) - first.begin();
}

Scaler::Scaler(double factor_, int width, int height)
  : factor(factor_)
{
  x.init(factor, width);
  y.init(factor, height);
}

core::Rect Scaler::affected(const core::Rect& r) const
{
  core::Rect out;
  x.affected(r.tl.x, r.br.x, &out.tl.x, &out.br.x);
  y.affected(r.tl.y, r.br.y, &out.tl.y, &out.br.y);
  return out;
}

void Scaler::scale(const uint8_t* src, size_t srcStride,
                   uint8_t* dst, size_t dstStride,
                   const core::Rect& r, bool opaque) const
{
  size_t bands;

  if (r.is_empty())
    return;

  if (r.area() < PARALLEL_PIXELS) {
    scaleBand(src, srcStride, dst, dstStride, r, opaque);
    return;
  }

  // Using more than this mostly just burns power, as we end up waiting
  // for memory. Simple copying gets there even sooner.
  bands = (x.taps == 1) ? 2 : 4;
  dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t i) {
    int start = r.height() * i / bands;
    int end = r.height() * (i + 1) / bands;
    scaleBand(src, srcStride, dst + start * dstStride, dstStride,
              core::Rect(r.tl.x, r.tl.y + start, r.br.x, r.tl.y + end),
              opaque);
  });
}

// Output is 8.8 fixed point
void Scaler::scaleRow(const uint32_t* src, uint16_t* dst,
                      int start, int end) const
{
  const int taps = x.taps;

  for (int i = start; i < end; i++) {
    const uint8_t* in = (const uint8_t*)(src + x.first[i]);
    const uint16_t* w = &x.weights[i * taps];

#ifdef __ARM_NEON
    if (taps == 2) {
      uint16x8_t pixels = vmovl_u8(vld1_u8(in));
      uint16x4_t sum = vmul_n_u16(vget_low_u16(pixels), w[0]);
      sum = vmla_n_u16(sum, vget_high_u16(pixels), w[1]);
      vst1_u16(dst, sum);
      dst += 4;
      continue;
    }
#endif

    for (int c = 0; c < 4; c++) {
      unsigned sum = 0;
      for (int j = 0; j < taps; j++)
        sum += in[j * 4 + c] * w[j];
      dst[c] = sum;
    }
    dst += 4;
  }
}

void Scaler::scaleBand(const uint8_t* src, size_t srcStride,
                       uint8_t* dst, size_t dstStride,
                       const core::Rect& r, bool opaque) const
{
  const int width = r.width();
  const uint32_t alpha = opaque ? 0xff000000 : 0;

  if (factor == 1.0) {
    for (int row = r.tl.y; row < r.br.y; row++) {
      const uint32_t* in = (const uint32_t*)(src + row * srcStride) + r.tl.x;
      uint32_t* out = (uint32_t*)dst;
      for (int i = 0; i < width; i++)
        out[i] = in[i] | alpha;
      dst += dstStride;
    }
    return;
  }

  // Whole factors are just copies of the same pixel
  if ((x.taps == 1) && (y.taps == 1)) {
    const int* first = &x.first[r.tl.x];
    for (int row = r.tl.y; row < r.br.y; row++) {
      const uint32_t* in = (const uint32_t*)(src + y.first[row] * srcStride);
      uint32_t* out = (uint32_t*)dst;
      for (int i = 0; i < width; i++)
        out[i] = in[first[i]] | alpha;
      dst += dstStride;
    }
    return;
  }

  // The most recent source rows, already scaled horizontally
  const int taps = y.taps;
  std::vector<uint16_t> rows(taps * width * 4);
  std::vector<int> have(taps, -1);
  std::vector<uint32_t> sums(taps > 2 ? width * 4 : 0);

  for (int row = r.tl.y; row < r.br.y; row++, dst += dstStride) {
    const uint16_t* w = &y.weights[row * taps];
    const int first = y.first[row];

    for (int j = 0; j < taps; j++) {
      int s = first + j;
      if ((w[j] == 0) || (have[s % taps] == s))
        continue;
      scaleRow((const uint32_t*)(src + s * srcStride),
               &rows[(s % taps) * width * 4], r.tl.x, r.br.x);
      have[s % taps] = s;
    }

    uint32_t* out = (uint32_t*)dst;

    if (taps <= 2) {
      const uint16_t* a = &rows[(first % taps) * width * 4];
      const uint16_t* b = &rows[((first + taps - 1) % taps) * width * 4];
      const uint16_t wa = w[0], wb = taps == 2 ? w[1] : 0;
      int i = 0;

#ifdef __ARM_NEON
      const uint32x4_t valpha = vdupq_n_u32(alpha);
      for (; i + 4 <= width; i += 4) {
        uint16x8_t a0 = vld1q_u16(a + i * 4), a1 = vld1q_u16(a + i * 4 + 8);
        uint16x8_t b0 = vld1q_u16(b + i * 4), b1 = vld1q_u16(b + i * 4 + 8);
        auto mix = [&](uint16x4_t p, uint16x4_t q) {
          return vrshrn_n_u32(vmlal_n_u16(vmull_n_u16(p, wa), q, wb), 16);
        };
        uint8x16_t res = vcombine_u8(
          vmovn_u16(vcombine_u16(mix(vget_low_u16(a0), vget_low_u16(b0)),
                                 mix(vget_high_u16(a0), vget_high_u16(b0)))),
          vmovn_u16(vcombine_u16(mix(vget_low_u16(a1), vget_low_u16(b1)),
                                 mix(vget_high_u16(a1), vget_high_u16(b1)))));
        vst1q_u32(out + i, vorrq_u32(vreinterpretq_u32_u8(res), valpha));
      }
#endif

      for (; i < width; i++) {
        uint32_t pixel = 0;
        for (int c = 0; c < 4; c++) {
          uint32_t sum = (uint32_t)a[i * 4 + c] * wa +
                         (uint32_t)b[i * 4 + c] * wb;
          pixel |= ((sum + 0x8000) >> 16) << (c * 8);
        }
        out[i] = pixel | alpha;
      }
    } else {
      std::fill(sums.begin(), sums.end(), 0x8000);
      for (int j = 0; j < taps; j++) {
        const uint16_t* in = &rows[((first + j) % taps) * width * 4];
        const uint32_t weight = w[j];
        if (weight == 0)
          continue;
        for (int i = 0; i < width * 4; i++)
          sums[i] += in[i] * weight;
      }
      for (int i = 0; i < width; i++)
        out[i] = (sums[i * 4] >> 16) | (sums[i * 4 + 1] >> 16) << 8 |
                 (sums[i * 4 + 2] >> 16) << 16 |
                 (sums[i * 4 + 3] >> 16) << 24 | alpha;
    }
  }
}
