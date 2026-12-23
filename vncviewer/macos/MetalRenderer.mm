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

#import <Metal/Metal.h>

#include <string.h>

#include <atomic>
#include <vector>

#include <core/LogWriter.h>

#include "Framebuffer.h"
#include "Renderer.h"
#include "Scaler.h"

static core::LogWriter vlog("MetalRenderer");

// Frames the GPU can be working on at the same time
static const int FRAME_COUNT = 3;

// Supported by everything that can run a recent macOS
static const int MAX_TEXTURE_SIZE = 16384;

// This does exactly the same integer calculations as Scaler, using the same
// weights, so that there is never any difference between the two. It is
// compiled when we start as the offline compiler requires all of Xcode.
static NSString* const SHADERS = @R"(
#include <metal_stdlib>
using namespace metal;

constant int tapsX [[function_constant(0)]];
constant int tapsY [[function_constant(1)]];

struct Vertex {
  float4 position [[position]];
};

// A single triangle that covers everything
vertex Vertex cover(uint id [[vertex_id]])
{
  Vertex out;
  out.position = float4(float2((id << 1) & 2, id & 2) * 2.0 - 1.0, 0.0, 1.0);
  return out;
}

fragment float4 scale(Vertex in [[stage_in]],
                      texture2d<uint> source [[texture(0)]],
                      constant int2& origin [[buffer(0)]],
                      const device int* firstX [[buffer(1)]],
                      const device ushort* weightsX [[buffer(2)]],
                      const device int* firstY [[buffer(3)]],
                      const device ushort* weightsY [[buffer(4)]])
{
  const int2 pos = int2(in.position.xy) + origin;
  const int2 first = int2(firstX[pos.x], firstY[pos.y]);
  uint3 sum = uint3(0x8000);

  for (int y = 0; y < tapsY; y++) {
    uint3 row = uint3(0);
    for (int x = 0; x < tapsX; x++)
      row += source.read(uint2(first + int2(x, y))).xyz *
             uint(weightsX[pos.x * tapsX + x]);
    sum += row * uint(weightsY[pos.y * tapsY + y]);
  }

  // The source is raw bytes, with blue first
  return float4(float3((sum >> 16).zyx) / 255.0, 1.0);
}
)";

namespace {

class MetalRenderer : public Renderer {
public:
  MetalRenderer();

  bool init();

  CALayer* layer() override { return content; }
  void setSource(Framebuffer* framebuffer, const Scaler* scaler) override;
  void setColorSpace(CGColorSpaceRef space) override;
  Result draw(const core::Region& damage, const core::Rect& visible,
              CGRect frame, double backing) override;
  bool failed() override { return shared->failed; }
  void trim() override;

private:
  bool createTexture();
  bool createPipeline();
  bool upload(id<MTLCommandBuffer> commands, int slot);

private:
  // Things used by the completion handlers, which can outlive us
  struct Shared {
    std::atomic<bool> busy[FRAME_COUNT];
    std::atomic<bool> failed;
  };

  CAMetalLayer* content;
  id<MTLDevice> device;
  id<MTLCommandQueue> queue;
  id<MTLLibrary> library;

  id<MTLRenderPipelineState> pipeline;
  int pipelineTapsX, pipelineTapsY;

  Framebuffer* framebuffer;
  const Scaler* scaler;

  // The GPU's copy of the framebuffer. Only the GPU touches this, so
  // everything is in order without any need to wait for it.
  id<MTLTexture> texture;
  id<MTLBuffer> firstX, weightsX, firstY, weightsY;

  // Changed parts, on their way to the texture. Each one is only written to
  // when the GPU is done with it.
  id<MTLBuffer> staging[FRAME_COUNT];
  std::shared_ptr<Shared> shared;

  // What the texture lacks, in remote pixels
  core::Region stale;
  // What was last drawn
  core::Rect drawn;
};

}

std::unique_ptr<Renderer> createMetalRenderer()
{
  std::unique_ptr<MetalRenderer> renderer(new MetalRenderer());
  if (!renderer->init())
    return nullptr;
  return renderer;
}

MetalRenderer::MetalRenderer()
  : content(nil), pipelineTapsX(0), pipelineTapsY(0),
    framebuffer(nullptr), scaler(nullptr), shared(new Shared())
{
  for (std::atomic<bool>& busy : shared->busy)
    busy = false;
  shared->failed = false;
}

bool MetalRenderer::init()
{
  NSError* error = nil;

  device = MTLCreateSystemDefaultDevice();
  if (device == nil) {
    vlog.info("There is no Metal device");
    return false;
  }

  queue = [device newCommandQueue];
  library = [device newLibraryWithSource:SHADERS options:nil error:&error];
  if ((queue == nil) || (library == nil)) {
    vlog.error("Failed to set up Metal: %s",
               error ? error.localizedDescription.UTF8String
                     : "No command queue");
    return false;
  }

  content = [CAMetalLayer layer];
  content.device = device;
  content.pixelFormat = MTLPixelFormatBGRA8Unorm;
  content.framebufferOnly = YES;
  content.maximumDrawableCount = 3;

  // Find any problems now, rather than when we're about to draw
  scaler = nullptr;
  if (!createPipeline())
    return false;

  vlog.info("Using Metal on %s", device.name.UTF8String);

  return true;
}

void MetalRenderer::setSource(Framebuffer* framebuffer_,
                              const Scaler* scaler_)
{
  if (framebuffer_ != framebuffer) {
    texture = nil;
    stale.clear();
  }

  framebuffer = framebuffer_;
  scaler = scaler_;
  drawn.clear();

  // The GPU might still need the old ones, so never modify them
  firstX = weightsX = firstY = weightsY = nil;
}

void MetalRenderer::setColorSpace(CGColorSpaceRef space)
{
  // We don't know anything about the colours of the session, so avoid
  // any conversion by claiming it is the same as the display
  content.colorspace = space;
  drawn.clear();
}

void MetalRenderer::trim()
{
  for (int i = 0; i < FRAME_COUNT; i++) {
    if (!shared->busy[i])
      staging[i] = nil;
  }
}

bool MetalRenderer::createTexture()
{
  MTLTextureDescriptor* descriptor;

  if ((framebuffer->width() > MAX_TEXTURE_SIZE) ||
      (framebuffer->height() > MAX_TEXTURE_SIZE)) {
    vlog.info("The session is too large for Metal");
    return false;
  }

  descriptor = [MTLTextureDescriptor
    texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Uint
                                 width:framebuffer->width()
                                height:framebuffer->height()
                             mipmapped:NO];
  descriptor.storageMode = MTLStorageModePrivate;
  descriptor.usage = MTLTextureUsageShaderRead;
  texture = [device newTextureWithDescriptor:descriptor];
  if (texture == nil) {
    vlog.error("Failed to create a %dx%d texture",
               framebuffer->width(), framebuffer->height());
    return false;
  }

  stale.reset(framebuffer->getRect());

  return true;
}

bool MetalRenderer::createPipeline()
{
  MTLFunctionConstantValues* constants;
  MTLRenderPipelineDescriptor* descriptor;
  NSError* error = nil;
  int tapsX = scaler ? scaler->horizontal().taps : 1;
  int tapsY = scaler ? scaler->vertical().taps : 1;

  if ((pipeline != nil) &&
      (pipelineTapsX == tapsX) && (pipelineTapsY == tapsY))
    return true;

  constants = [[MTLFunctionConstantValues alloc] init];
  [constants setConstantValue:&tapsX type:MTLDataTypeInt atIndex:0];
  [constants setConstantValue:&tapsY type:MTLDataTypeInt atIndex:1];

  descriptor = [[MTLRenderPipelineDescriptor alloc] init];
  descriptor.vertexFunction = [library newFunctionWithName:@"cover"];
  descriptor.fragmentFunction = [library newFunctionWithName:@"scale"
                                              constantValues:constants
                                                       error:&error];
  descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
  if (descriptor.fragmentFunction != nil)
    pipeline = [device newRenderPipelineStateWithDescriptor:descriptor
                                                      error:&error];
  else
    pipeline = nil;
  if (pipeline == nil) {
    vlog.error("Failed to set up Metal: %s",
               error.localizedDescription.UTF8String);
    return false;
  }

  pipelineTapsX = tapsX;
  pipelineTapsY = tapsY;

  return true;
}

// Copies everything that is stale, and has the GPU put it in the texture
bool MetalRenderer::upload(id<MTLCommandBuffer> commands, int slot)
{
  std::vector<core::Rect> rects;
  id<MTLBlitCommandEncoder> encoder;
  const uint8_t* source;
  uint8_t* data;
  size_t size, offset;
  int stride;

  stale.get_rects(&rects);
  if (rects.empty())
    return true;

  size = 0;
  for (const core::Rect& r : rects)
    size += (size_t)r.area() * 4;

  if ((staging[slot] == nil) || (staging[slot].length < size)) {
    // Avoid having to do this for every small increase
    size_t rounded = (size + 0xfffff) & ~(size_t)0xfffff;
    staging[slot] = [device
      newBufferWithLength:rounded
                  options:MTLResourceStorageModeShared |
                          MTLResourceCPUCacheModeWriteCombined];
    if (staging[slot] == nil) {
      vlog.error("Failed to create a buffer of %zu bytes", rounded);
      return false;
    }
  }

  source = framebuffer->getBuffer(framebuffer->getRect(), &stride);
  data = (uint8_t*)staging[slot].contents;
  offset = 0;

  encoder = [commands blitCommandEncoder];
  for (const core::Rect& r : rects) {
    const size_t rowBytes = r.width() * 4;

    for (int y = 0; y < r.height(); y++)
      memcpy(data + offset + y * rowBytes,
             source + ((size_t)(r.tl.y + y) * stride + r.tl.x) * 4,
             rowBytes);

    [encoder copyFromBuffer:staging[slot]
               sourceOffset:offset
          sourceBytesPerRow:rowBytes
        sourceBytesPerImage:rowBytes * r.height()
                 sourceSize:MTLSizeMake(r.width(), r.height(), 1)
                  toTexture:texture
           destinationSlice:0
           destinationLevel:0
          destinationOrigin:MTLOriginMake(r.tl.x, r.tl.y, 0)];
    offset += rowBytes * r.height();
  }
  [encoder endEncoding];

  return true;
}

Renderer::Result MetalRenderer::draw(const core::Region& damage,
                                     const core::Rect& visible,
                                     CGRect frame, double backing)
{
  id<CAMetalDrawable> drawable;
  id<MTLCommandBuffer> commands;
  id<MTLRenderCommandEncoder> encoder;
  MTLRenderPassDescriptor* pass;
  int32_t origin[2];
  bool moved;
  int slot;

  if (shared->failed)
    return Failed;

  stale.assign_union(damage);

  if (stale.is_empty() && (drawn == visible))
    return Done;

  slot = -1;
  for (int i = 0; i < FRAME_COUNT; i++) {
    if (!shared->busy[i])
      slot = i;
  }
  if (slot == -1)
    return Busy;

  if ((texture == nil) && !createTexture())
    return Failed;
  if (!createPipeline())
    return Failed;

  if (firstX == nil) {
    auto copy = [this](const void* data, size_t length) {
      return [device newBufferWithBytes:data length:length
                                options:MTLResourceStorageModeShared];
    };
    const Scaler::Axis& x = scaler->horizontal();
    const Scaler::Axis& y = scaler->vertical();
    firstX = copy(x.first.data(), x.first.size() * sizeof(int));
    weightsX = copy(x.weights.data(), x.weights.size() * sizeof(uint16_t));
    firstY = copy(y.first.data(), y.first.size() * sizeof(int));
    weightsY = copy(y.weights.data(), y.weights.size() * sizeof(uint16_t));
    if ((firstX == nil) || (weightsX == nil) ||
        (firstY == nil) || (weightsY == nil)) {
      firstX = nil;
      return Failed;
    }
  }

  // The contents must always match the size of the layer exactly, or
  // it will be scaled
  moved = !CGRectEqualToRect(content.frame, frame) ||
          (content.contentsScale != backing);
  if (moved) {
    content.contentsScale = backing;
    content.frame = frame;
    content.drawableSize = CGSizeMake(visible.width(), visible.height());
  }

  // Make sure a new position and the contents for it are shown together
  content.presentsWithTransaction = moved;

  drawable = [content nextDrawable];
  if (drawable == nil) {
    drawn.clear();
    return Busy;
  }

  commands = [queue commandBuffer];
  if (!upload(commands, slot))
    return Failed;

  pass = [MTLRenderPassDescriptor renderPassDescriptor];
  pass.colorAttachments[0].texture = drawable.texture;
  pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
  pass.colorAttachments[0].storeAction = MTLStoreActionStore;

  origin[0] = visible.tl.x;
  origin[1] = visible.tl.y;

  // Drawables don't keep their contents, so we always have to draw
  // everything
  encoder = [commands renderCommandEncoderWithDescriptor:pass];
  [encoder setRenderPipelineState:pipeline];
  [encoder setFragmentTexture:texture atIndex:0];
  [encoder setFragmentBytes:origin length:sizeof(origin) atIndex:0];
  [encoder setFragmentBuffer:firstX offset:0 atIndex:1];
  [encoder setFragmentBuffer:weightsX offset:0 atIndex:2];
  [encoder setFragmentBuffer:firstY offset:0 atIndex:3];
  [encoder setFragmentBuffer:weightsY offset:0 atIndex:4];
  [encoder drawPrimitives:MTLPrimitiveTypeTriangle
              vertexStart:0 vertexCount:3];
  [encoder endEncoding];

  shared->busy[slot] = true;
  std::shared_ptr<Shared> state = shared;
  [commands addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
    if (buffer.status == MTLCommandBufferStatusError) {
      vlog.error("Failed to draw using Metal: %s",
                 buffer.error.localizedDescription.UTF8String);
      state->failed = true;
    }
    state->busy[slot] = false;
  }];

  if (moved) {
    [commands commit];
    // This is just until the GPU knows about it, not until it is done
    [commands waitUntilScheduled];
    [drawable present];
  } else {
    [commands presentDrawable:drawable];
    [commands commit];
  }

  stale.clear();
  drawn = visible;

  return Done;
}
