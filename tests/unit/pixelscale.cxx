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

#include <gtest/gtest.h>

#include "macos/PixelScale.h"

static const double ZOOMS[] = { 0.5, 0.67, 0.75, 0.9, 1.0, 1.1, 1.25, 4.0/3,
                                1.3333, 1.5, 1.75, 2.0, 2.37, 3.0, 4.0 };
static const double BACKINGS[] = { 1.0, 2.0, 3.0 };

TEST(PixelScale, actualPixelsOnRetina)
{
  PixelScale s(1.0, 2.0);

  EXPECT_EQ(s.backingPerPixel(), 1.0);
  EXPECT_EQ(s.toPoints(1001), 500.5);
  EXPECT_EQ(s.sizeInPoints(1001), 500.5);
  EXPECT_EQ(s.toWholePoints(1001), 501);
  EXPECT_EQ(s.toWholePoints(1000), 500);
  EXPECT_EQ(s.toPixels(500.5), 1001);
}

TEST(PixelScale, doubleOnRetina)
{
  PixelScale s(2.0, 2.0);

  EXPECT_EQ(s.backingPerPixel(), 2.0);
  EXPECT_EQ(s.toPoints(1001), 1001.0);
  EXPECT_EQ(s.toPixels(1001), 1001);
}

TEST(PixelScale, fractionsAreRoundedToBackingPixels)
{
  // 1001 * 1.5 = 1501.5, 1001 * 1.25 = 1251.25
  EXPECT_EQ(PixelScale(1.5, 2.0).sizeInPoints(1001), 751.0);
  EXPECT_EQ(PixelScale(1.25, 2.0).sizeInPoints(1001), 625.5);
  EXPECT_EQ(PixelScale(1.25, 2.0).toWholePoints(1001), 626);
}

TEST(PixelScale, invalidValues)
{
  EXPECT_EQ(PixelScale(1.0, 0.0).backingPerPoint(), 1.0);
  EXPECT_EQ(PixelScale(0.0, 2.0).backingPerPixel(), 1.0);
}

TEST(PixelScale, everyPixelIsReachable)
{
  for (double backing : BACKINGS) {
    for (double zoom : ZOOMS) {
      PixelScale s(zoom, backing);
      int wrong = 0;
      for (int i = 0; i < 6000; i++) {
        core::Point a = s.pixelAt(s.toPoints(i), 0, 6000, 1);
        core::Point b = s.pixelAt(s.toPoints(i) + s.toPoints(1) / 2, 0,
                                  6000, 1);
        if ((a.x != i) || (b.x != i))
          wrong++;
      }
      EXPECT_EQ(wrong, 0);
    }
  }
}

TEST(PixelScale, everyPixelHasABackingPixel)
{
  // The pointer can't be more precise than the display, so at 100% and
  // above there has to be at least one position for everything
  for (double backing : BACKINGS) {
    for (double zoom : ZOOMS) {
      PixelScale s(zoom, backing);
      int size = lround(s.sizeInPoints(3001) * backing);
      int next = 0, wrong = 0;
      for (int i = 0; i < size; i++) {
        int x = s.pixelAt((i + 0.5) / backing, 0, 3001, 1).x;
        if (zoom < 1.0)
          wrong += x < next;
        else
          wrong += (x != next) && (x != next + 1);
        next = x;
      }
      EXPECT_EQ(wrong, 0);
      EXPECT_EQ(next, 3000);
    }
  }
}

TEST(PixelScale, pointerIsLimitedToSession)
{
  for (double zoom : ZOOMS) {
    PixelScale s(zoom, 2.0);

    EXPECT_EQ(s.pixelAt(-5, -0.25, 100, 50).x, 0);
    EXPECT_EQ(s.pixelAt(-5, -0.25, 100, 50).y, 0);
    EXPECT_EQ(s.pixelAt(s.toPoints(100), s.toPoints(50), 100, 50).x, 99);
    EXPECT_EQ(s.pixelAt(s.toPoints(100), s.toPoints(50), 100, 50).y, 49);
  }
}

TEST(PixelScale, resizeSettles)
{
  // Requesting a size, and fitting the window to it, must not cause yet
  // another size to be requested
  for (double backing : BACKINGS) {
    for (double zoom : ZOOMS) {
      PixelScale s(zoom, backing);
      int wrong = 0;
      for (int i = 1; i < 6000; i++) {
        if (s.sessionSize(s.toWholePoints(i), i) != i)
          wrong++;
      }
      EXPECT_EQ(wrong, 0);
    }
  }
}

TEST(PixelScale, sessionSizeFillsWindow)
{
  // As large as possible, but never so large that it has to be scrolled
  for (double backing : BACKINGS) {
    for (double zoom : ZOOMS) {
      PixelScale s(zoom, backing);
      int wrong = 0;
      for (int points = 10; points < 3000; points++) {
        int size = s.sessionSize(points, 1);
        if ((s.sizeInPoints(size) > points) ||
            (s.sizeInPoints(size + 1) <= points) ||
            (s.sessionSize(points, size) != size))
          wrong++;
      }
      EXPECT_EQ(wrong, 0);
    }
  }
}

TEST(PixelScale, sessionSizeUsesBackingPixels)
{
  EXPECT_EQ(PixelScale(1.0, 2.0).sessionSize(1920, 100), 3840);
  EXPECT_EQ(PixelScale(1.5, 2.0).sessionSize(1920, 100), 2560);
  EXPECT_EQ(PixelScale(2.0, 2.0).sessionSize(1920, 100), 1920);
  EXPECT_EQ(PixelScale(1.0, 2.0).sessionSize(0, 100), 1);
}

TEST(PixelScale, fitKeepsEverythingVisible)
{
  for (double backing : BACKINGS) {
    int wrong = 0;
    for (int w = 100; w < 2000; w += 7) {
      for (int h = 100; h < 1300; h += 31) {
        PixelScale s(PixelScale::fit(w, h, backing, 1601, 1001), backing);
        double sw = s.sizeInPoints(1601), sh = s.sizeInPoints(1001);
        if ((sw > w) || (sh > h) || ((sw < w) && (sh < h)))
          wrong++;
      }
    }
    EXPECT_EQ(wrong, 0);
  }
}

TEST(PixelScale, align)
{
  EXPECT_EQ(PixelScale(1.0, 2.0).align(10.3), 10.5);
  EXPECT_EQ(PixelScale(1.5, 2.0).align(10.2), 10.0);
  EXPECT_EQ(PixelScale(1.5, 1.0).align(10.4), 10.0);
}
