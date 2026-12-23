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

#import <CoreVideo/CoreVideo.h>
#import <IOSurface/IOSurface.h>

#include <vector>

#include <core/LogWriter.h>

#include "Framebuffer.h"
#include "Renderer.h"
#include "Scaler.h"

static core::LogWriter vlog("CpuRenderer");

// One on screen, one waiting to be shown, and one to draw to
static const int SURFACE_COUNT = 3;

namespace {

class CpuRenderer : public Renderer {
public:
  CpuRenderer();
  ~CpuRenderer();

  CALayer* layer() override { return content; }
  void setSource(Framebuffer* framebuffer, const Scaler* scaler) override;
  void setColorSpace(CGColorSpaceRef space) override;
  Result draw(const core::Region& damage, const core::Rect& visible,
              CGRect frame, double backing) override;

private:
  void releaseSurfaces();
  IOSurfaceRef createSurface(int width, int height);

private:
  CALayer* content;
  Framebuffer* framebuffer;
  const Scaler* scaler;
  CFPropertyListRef colorSpace;

  IOSurfaceRef surfaces[SURFACE_COUNT];
  // What needs to be redrawn, in remote pixels...
  core::Region stale[SURFACE_COUNT];
  // ...unless it was for something else entirely
  core::Rect drawn[SURFACE_COUNT];
  int current;
};

}

std::unique_ptr<Renderer> createCpuRenderer()
{
  return std::unique_ptr<Renderer>(new CpuRenderer());
}

CpuRenderer::CpuRenderer()
  : framebuffer(nullptr), scaler(nullptr), colorSpace(nullptr),
    surfaces(), current(-1)
{
  content = [CALayer layer];
}

CpuRenderer::~CpuRenderer()
{
  releaseSurfaces();
  if (colorSpace != nullptr)
    CFRelease(colorSpace);
}

void CpuRenderer::setSource(Framebuffer* framebuffer_, const Scaler* scaler_)
{
  if (framebuffer_ != framebuffer)
    releaseSurfaces();

  framebuffer = framebuffer_;
  scaler = scaler_;

  // Everything has to be redrawn, even if it is the same size
  for (core::Rect& rect : drawn)
    rect.clear();

  if (framebuffer == nullptr)
    content.contents = nil;
}

void CpuRenderer::setColorSpace(CGColorSpaceRef space)
{
  releaseSurfaces();
  if (colorSpace != nullptr)
    CFRelease(colorSpace);
  colorSpace = space ? CGColorSpaceCopyPropertyList(space) : nullptr;
}

void CpuRenderer::releaseSurfaces()
{
  for (IOSurfaceRef& surface : surfaces) {
    if (surface != nullptr)
      CFRelease(surface);
    surface = nullptr;
  }
  current = -1;
}

IOSurfaceRef CpuRenderer::createSurface(int width, int height)
{
  IOSurfaceRef surface;
  size_t stride;

  stride = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, (size_t)width * 4);

  NSDictionary* properties = @{
    (id)kIOSurfaceWidth: @(width),
    (id)kIOSurfaceHeight: @(height),
    (id)kIOSurfaceBytesPerElement: @4,
    (id)kIOSurfaceBytesPerRow: @(stride),
    (id)kIOSurfacePixelFormat: @((unsigned)kCVPixelFormatType_32BGRA),
  };

  surface = IOSurfaceCreate((__bridge CFDictionaryRef)properties);
  if (surface == nullptr) {
    vlog.error("Failed to create a %dx%d surface", width, height);
    return nullptr;
  }

  // We don't know anything about the colours of the session, so avoid
  // any conversion by claiming it is the same as the display
  if (colorSpace != nullptr)
    IOSurfaceSetValue(surface, kIOSurfaceColorSpace, colorSpace);

  return surface;
}

Renderer::Result CpuRenderer::draw(const core::Region& damage,
                                   const core::Rect& visible,
                                   CGRect frame, double backing)
{
  IOSurfaceRef surface;
  uint8_t* data;
  size_t stride;
  const uint8_t* source;
  int sourceStride;
  int next;

  (void)backing;

  for (core::Region& region : stale)
    region.assign_union(damage);

  if (current != -1) {
    if ((visible.width() != (int)IOSurfaceGetWidth(surfaces[current])) ||
        (visible.height() != (int)IOSurfaceGetHeight(surfaces[current])))
      releaseSurfaces();
    else if (stale[current].is_empty() && (drawn[current] == visible))
      return Done;
  }

  // Avoid anything the window server is still using
  next = -1;
  for (int i = 1; i <= SURFACE_COUNT; i++) {
    int candidate = (current + i) % SURFACE_COUNT;
    if (candidate == current)
      continue;
    if ((surfaces[candidate] == nullptr) ||
        !IOSurfaceIsInUse(surfaces[candidate])) {
      next = candidate;
      break;
    }
    if (next == -1)
      next = candidate;
  }

  if (surfaces[next] == nullptr) {
    surfaces[next] = createSurface(visible.width(), visible.height());
    if (surfaces[next] == nullptr)
      return Busy;
    drawn[next].clear();
  }

  surface = surfaces[next];
  source = framebuffer->getBuffer(framebuffer->getRect(), &sourceStride);

  IOSurfaceLock(surface, 0, nullptr);
  data = (uint8_t*)IOSurfaceGetBaseAddress(surface);
  stride = IOSurfaceGetBytesPerRow(surface);
  if (drawn[next] != visible) {
    scaler->scale(source, sourceStride * 4, data, stride, visible);
  } else {
    std::vector<core::Rect> rects;
    stale[next].get_rects(&rects);
    for (const core::Rect& r : rects) {
      core::Rect out = scaler->affected(r).intersect(visible);
      scaler->scale(source, sourceStride * 4,
                    data + (out.tl.y - visible.tl.y) * stride +
                    (out.tl.x - visible.tl.x) * 4, stride, out);
    }
  }
  IOSurfaceUnlock(surface, 0, nullptr);
  drawn[next] = visible;
  stale[next].clear();
  current = next;

  content.frame = frame;
  content.contents = (__bridge id)surface;

  return Done;
}
