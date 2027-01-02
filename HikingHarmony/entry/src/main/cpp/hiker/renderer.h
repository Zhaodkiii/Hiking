#pragma once

#include <cstddef>
#include <cstdint>
#include <vector>

namespace hiker {
// Each row of the frame packet is built in TrailMesh.ets. The first row
// contains the root transform and the rest reference immutable GLB views.
constexpr size_t STRIDE = 20;
using Bytes = std::vector<uint8_t>;
bool render(const Bytes &model, const std::vector<float> &pose, int width, int height, Bytes &pixels);
}
