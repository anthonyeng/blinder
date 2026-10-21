// Quick per-frame filter that runs on the GPU for every camera frame (30 fps).
//
// Three small compute kernels answer three questions about a frame:
//   1. rowStats            — is it sharp?  (variance of the Laplacian)  and how bright is it?
//   2. lumaThumbnail       — a tiny 64x36 grey version of the frame, used for ...
//   3. thumbnailDifference — ... is it new? (mean absolute difference vs the last kept frame)
//
// Every kernel writes per-row partial sums; the CPU adds up a few dozen numbers afterwards.
// That keeps the shaders simple (no atomics) and the result exact.

#include <metal_stdlib>
using namespace metal;

// Must match QuickFilterParams.swift.
struct StatsParams {
    uint width;   // frame width in pixels
    uint height;  // frame height in pixels
    uint step;    // sample every `step` pixels (2 = half resolution)
    uint rows;    // number of sampled rows = number of threads
};

struct ThumbParams {
    uint width;        // frame width
    uint height;       // frame height
    uint thumbWidth;   // thumbnail width (64)
    uint thumbHeight;  // thumbnail height (36)
};

// Perceived brightness of a pixel (ITU-R BT.601 weights), 0...1.
static inline float luma(half4 pixel) {
    return dot(float3(pixel.rgb), float3(0.299, 0.587, 0.114));
}

// One thread per sampled row. For every sampled pixel it computes the Laplacian
//     4*center - left - right - up - down
// (large where there are sharp edges, near zero when the image is blurred) and accumulates
// sum, sum of squares, brightness and count. variance = E[L^2] - E[L]^2 is done on the CPU.
kernel void rowStats(texture2d<half, access::read> frame [[texture(0)]],
                     device float4 *partials [[buffer(0)]],
                     constant StatsParams &p [[buffer(1)]],
                     uint row [[thread_position_in_grid]])
{
    if (row >= p.rows) {
        return;
    }
    const uint s = p.step;
    const uint y = (row + 1) * s;          // skip the border row
    float lapSum = 0.0, lapSquares = 0.0, lumaSum = 0.0, count = 0.0;

    if (y + s < p.height) {
        for (uint x = s; x + s < p.width; x += s) {
            const float center = luma(frame.read(uint2(x, y)));
            const float left   = luma(frame.read(uint2(x - s, y)));
            const float right  = luma(frame.read(uint2(x + s, y)));
            const float up     = luma(frame.read(uint2(x, y - s)));
            const float down   = luma(frame.read(uint2(x, y + s)));
            const float laplacian = (4.0 * center - left - right - up - down) * 255.0;
            lapSum += laplacian;
            lapSquares += laplacian * laplacian;
            lumaSum += center;
            count += 1.0;
        }
    }
    partials[row] = float4(lapSum, lapSquares, lumaSum, count);
}

// One thread per thumbnail pixel: averages a 4x4 grid of samples inside its block.
kernel void lumaThumbnail(texture2d<half, access::read> frame [[texture(0)]],
                          device float *thumbnail [[buffer(0)]],
                          constant ThumbParams &p [[buffer(1)]],
                          uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.thumbWidth || gid.y >= p.thumbHeight) {
        return;
    }
    const uint x0 = gid.x * p.width / p.thumbWidth;
    const uint y0 = gid.y * p.height / p.thumbHeight;
    const uint blockWidth = max(1u, p.width / p.thumbWidth);
    const uint blockHeight = max(1u, p.height / p.thumbHeight);

    float sum = 0.0;
    for (uint j = 0; j < 4; ++j) {
        for (uint i = 0; i < 4; ++i) {
            const uint x = min(x0 + (i * blockWidth) / 4, p.width - 1);
            const uint y = min(y0 + (j * blockHeight) / 4, p.height - 1);
            sum += luma(frame.read(uint2(x, y)));
        }
    }
    thumbnail[gid.y * p.thumbWidth + gid.x] = sum / 16.0;
}

// One thread per thumbnail row: sum of |current - reference|.
kernel void thumbnailDifference(device const float *current [[buffer(0)]],
                                device const float *reference [[buffer(1)]],
                                device float *rowDifference [[buffer(2)]],
                                constant ThumbParams &p [[buffer(3)]],
                                uint row [[thread_position_in_grid]])
{
    if (row >= p.thumbHeight) {
        return;
    }
    float sum = 0.0;
    for (uint x = 0; x < p.thumbWidth; ++x) {
        const uint index = row * p.thumbWidth + x;
        sum += fabs(current[index] - reference[index]);
    }
    rowDifference[row] = sum;
}
