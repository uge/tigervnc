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

TEST(PixelScale, nativeOnRetina)
{
  PixelScale s(PixelScale::Native, 2.0);

  EXPECT_EQ(s.backingPerPixel(), 1.0);
  EXPECT_EQ(s.toPoints(1001), 500.5);
  EXPECT_EQ(s.toWholePoints(1001), 501);
  EXPECT_EQ(s.toWholePoints(1000), 500);
  EXPECT_EQ(s.toPixels(500.5), 1001);
}

TEST(PixelScale, doubleOnRetina)
{
  PixelScale s(PixelScale::Double, 2.0);

  EXPECT_EQ(s.backingPerPixel(), 2.0);
  EXPECT_EQ(s.toPoints(1001), 1001.0);
  EXPECT_EQ(s.toPixels(1001), 1001);
}

TEST(PixelScale, modesMatchOnNormalDisplay)
{
  PixelScale n(PixelScale::Native, 1.0), d(PixelScale::Double, 1.0);

  EXPECT_EQ(n.toPoints(1001), 1001.0);
  EXPECT_EQ(d.toPoints(1001), 1001.0);
  EXPECT_EQ(n.backingPerPixel(), 1.0);
  EXPECT_EQ(d.backingPerPixel(), 1.0);
}

TEST(PixelScale, invalidBacking)
{
  EXPECT_EQ(PixelScale(PixelScale::Native, 0.0).backingPerPoint(), 1.0);
}

TEST(PixelScale, everyPixelIsReachable)
{
  for (double backing : { 1.0, 2.0, 3.0 }) {
    for (PixelScale::Mode mode : { PixelScale::Native, PixelScale::Double }) {
      PixelScale s(mode, backing);
      int wrong = 0;
      for (int i = 0; i < 6000; i++) {
        // Both the very edge, and the middle
        core::Point a = s.pixelAt(s.toPoints(i), 0, 6000, 1);
        core::Point b = s.pixelAt(s.toPoints(i) + s.toPoints(1) / 2, 0,
                                  6000, 1);
        if ((a.x != i) || (b.x != i) || (s.toPixels(s.toPoints(i)) != i))
          wrong++;
      }
      EXPECT_EQ(wrong, 0);
    }
  }
}

TEST(PixelScale, pointerIsLimitedToSession)
{
  PixelScale s(PixelScale::Native, 2.0);

  EXPECT_EQ(s.pixelAt(-5, -0.25, 100, 50).x, 0);
  EXPECT_EQ(s.pixelAt(-5, -0.25, 100, 50).y, 0);
  EXPECT_EQ(s.pixelAt(50, 25, 100, 50).x, 99);
  EXPECT_EQ(s.pixelAt(50, 25, 100, 50).y, 49);
}

TEST(PixelScale, resizeSettles)
{
  // Requesting a size, and fitting the window to it, must not cause yet
  // another size to be requested
  for (double backing : { 1.0, 2.0, 3.0 }) {
    for (PixelScale::Mode mode : { PixelScale::Native, PixelScale::Double }) {
      PixelScale s(mode, backing);
      int wrong = 0;
      for (int i = 1; i < 6000; i++) {
        if (s.sessionSize(s.toWholePoints(i), i) != i)
          wrong++;
      }
      EXPECT_EQ(wrong, 0);
    }
  }
}

TEST(PixelScale, sessionSizeUsesBackingPixels)
{
  EXPECT_EQ(PixelScale(PixelScale::Native, 2.0).sessionSize(1920, 100), 3840);
  EXPECT_EQ(PixelScale(PixelScale::Double, 2.0).sessionSize(1920, 100), 1920);
  EXPECT_EQ(PixelScale(PixelScale::Native, 2.0).sessionSize(0, 100), 1);
}

TEST(PixelScale, align)
{
  EXPECT_EQ(PixelScale(PixelScale::Native, 2.0).align(10.3), 10.5);
  EXPECT_EQ(PixelScale(PixelScale::Double, 2.0).align(10.2), 10.0);
  EXPECT_EQ(PixelScale(PixelScale::Native, 1.0).align(10.4), 10.0);
}
