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
#include <stdlib.h>
#include <string.h>

#include <vector>

#include <gtest/gtest.h>

#include "macos/Scaler.h"

static const int W = 157, H = 101;
static const double FACTORS[] = { 0.5, 0.67, 0.75, 1.0, 1.1, 1.25, 4.0/3,
                                  1.3333, 1.5, 1.75, 2.0, 2.37, 3.0, 4.0 };

typedef std::vector<uint32_t> Image;

static Image noise(int w, int h)
{
  Image img(w * h);
  srand(4711);
  for (uint32_t& p : img)
    p = (rand() & 0xffff) << 16 | (rand() & 0xffff);
  return img;
}

static Image scaleAll(const Scaler& s, const Image& src, int w)
{
  Image out(s.width() * s.height());
  s.scale((const uint8_t*)src.data(), w * 4, (uint8_t*)out.data(),
          s.width() * 4, core::Rect(0, 0, s.width(), s.height()));
  return out;
}

TEST(Scaler, wholeFactorsAreExact)
{
  Image src = noise(W, H);
  for (int f : { 1, 2, 3, 4 }) {
    Scaler s(f, W, H);
    Image out = scaleAll(s, src, W);
    int wrong = 0;
    EXPECT_EQ(s.width(), W * f);
    EXPECT_EQ(s.height(), H * f);
    for (int y = 0; y < H * f; y++)
      for (int x = 0; x < W * f; x++)
        if (out[y * W * f + x] != (src[y / f * W + x / f] | 0xff000000))
          wrong++;
    EXPECT_EQ(wrong, 0);
  }
}

TEST(Scaler, matchesAreaAverage)
{
  Image src = noise(W, H);
  for (double f : FACTORS) {
    Scaler s(f, W, H);
    Image out = scaleAll(s, src, W);
    double worst = 0;
    for (int y = 0; y < s.height(); y++) {
      for (int x = 0; x < s.width(); x++) {
        double x0 = x / f, x1 = fmin((x + 1) / f, W);
        double y0 = y / f, y1 = fmin((y + 1) / f, H);
        double sum = 0;
        for (int v = floor(y0); v < fmin(ceil(y1), H); v++)
          for (int u = floor(x0); u < fmin(ceil(x1), W); u++)
            sum += (src[v * W + u] >> 8 & 0xff) *
                   fmax(0, fmin(x1, u + 1) - fmax(x0, u)) *
                   fmax(0, fmin(y1, v + 1) - fmax(y0, v));
        sum /= (x1 - x0) * (y1 - y0);
        worst = fmax(worst, fabs(sum - (out[y * s.width() + x] >> 8 & 0xff)));
      }
    }
    EXPECT_EQ(worst <= 2.5, true);
  }
}

TEST(Scaler, flatAreasAreUnchanged)
{
  for (double f : FACTORS) {
    for (uint32_t colour : { 0xff000000, 0xffffffff, 0xff123456 }) {
      Scaler s(f, W, H);
      Image out = scaleAll(s, Image(W * H, colour), W);
      int wrong = 0;
      for (uint32_t p : out)
        wrong += p != colour;
      EXPECT_EQ(wrong, 0);
    }
  }
}

TEST(Scaler, partialUpdatesMatchFullUpdate)
{
  for (double f : FACTORS) {
    Scaler s(f, W, H);
    Image src = noise(W, H);
    Image shown = scaleAll(s, src, W);
    int wrong = 0;
    for (int i = 0; i < 300; i++) {
      core::Rect r, a;
      r.tl.x = rand() % W;
      r.tl.y = rand() % H;
      r.br.x = r.tl.x + 1 + rand() % (i % 3 ? 4 : W - r.tl.x);
      r.br.y = r.tl.y + 1 + rand() % (i % 3 ? 4 : H - r.tl.y);
      r = r.intersect(core::Rect(0, 0, W, H));
      for (int y = r.tl.y; y < r.br.y; y++)
        for (int x = r.tl.x; x < r.br.x; x++)
          src[y * W + x] = rand();
      a = s.affected(r);
      s.scale((const uint8_t*)src.data(), W * 4,
              (uint8_t*)&shown[a.tl.y * s.width() + a.tl.x],
              s.width() * 4, a);
      wrong += shown != scaleAll(s, src, W);
    }
    EXPECT_EQ(wrong, 0);
  }
}

TEST(Scaler, largeUpdatesMatchSmallOnes)
{
  // Large things are done in parallel
  const int w = 1201, h = 803;
  Image src = noise(w, h);
  for (double f : { 0.75, 1.25, 1.3333, 1.5, 1.75 }) {
    Scaler s(f, w, h);
    Image full = scaleAll(s, src, w), tiles(full.size());
    for (int y = 0; y < s.height(); y += 97) {
      for (int x = 0; x < s.width(); x += 131) {
        core::Rect r(x, y, std::min(x + 131, s.width()),
                     std::min(y + 97, s.height()));
        s.scale((const uint8_t*)src.data(), w * 4,
                (uint8_t*)&tiles[y * s.width() + x], s.width() * 4, r);
      }
    }
    EXPECT_EQ(full == tiles, true);
  }
}

TEST(Scaler, tinySources)
{
  for (double f : { 0.05, 0.5, 0.75, 1.5, 4.0 }) {
    for (int w : { 1, 2, 3 }) {
      Scaler s(f, w, 1);
      Image out = scaleAll(s, Image(w, 0xff808080), w);
      EXPECT_EQ(out.size() >= 1, true);
      EXPECT_EQ(out.back(), 0xff808080);
    }
  }
}
