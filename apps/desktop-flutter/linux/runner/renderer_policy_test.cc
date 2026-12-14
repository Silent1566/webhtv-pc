#include "renderer_policy.h"

#include <cassert>
#include <cstdio>

int main() {
  // Software renderers disable Impeller by default.
  assert(!webhtv_should_enable_impeller(nullptr, nullptr,
                                        "llvmpipe (LLVM 20.1.8, 128 bits)"));
  assert(!webhtv_should_enable_impeller(nullptr, nullptr, "softpipe"));
  assert(!webhtv_should_enable_impeller(nullptr, nullptr, "Mesa DRI swrast"));
  assert(!webhtv_should_enable_impeller(nullptr, nullptr, "SwiftShader"));
  assert(!webhtv_should_enable_impeller(nullptr, nullptr, "Software Rasterizer"));
  assert(webhtv_should_enable_impeller(nullptr, nullptr, nullptr));
  assert(webhtv_should_enable_impeller(nullptr, nullptr, ""));
  assert(!webhtv_should_enable_impeller("auto", nullptr, "LLVMPIPE"));
  assert(!webhtv_should_enable_impeller(" ", "YES", "Intel"));
  assert(webhtv_should_enable_impeller(nullptr, nullptr, "virgl (llvmpipe)"));
  assert(webhtv_should_enable_impeller("auto", nullptr, "Intel"));

  // LIBGL_ALWAYS_SOFTWARE forces Skia even if renderer string looks hardware.
  assert(!webhtv_should_enable_impeller(nullptr, "1", "NVIDIA GeForce RTX 4070"));
  assert(!webhtv_should_enable_impeller(nullptr, "true", "AMD Radeon RX 7800"));
  assert(webhtv_should_enable_impeller(nullptr, "0", "NVIDIA GeForce RTX 4070"));

  // Hardware GPUs keep Impeller enabled.
  assert(webhtv_should_enable_impeller(nullptr, nullptr, "NVIDIA GeForce RTX 4070"));
  assert(webhtv_should_enable_impeller(nullptr, nullptr, "AMD Radeon RX 7800 XT"));
  assert(webhtv_should_enable_impeller(nullptr, nullptr, "Mesa Intel(R) Xe Graphics"));
  assert(webhtv_should_enable_impeller(nullptr, nullptr, "virgl (AMD Radeon)"));

  // Explicit WEBHTV_IMPELLER override always wins.
  assert(webhtv_should_enable_impeller("1", "1", "llvmpipe (LLVM 20.1.8)"));
  assert(webhtv_should_enable_impeller("true", nullptr, "llvmpipe"));
  assert(!webhtv_should_enable_impeller("0", nullptr, "NVIDIA GeForce RTX 4070"));
  assert(!webhtv_should_enable_impeller("false", nullptr, "AMD Radeon RX 7800"));
  assert(!webhtv_should_enable_impeller("off", nullptr, "Mesa Intel(R) Xe"));

  std::puts("renderer_policy_test: ALL PASSED");
  return 0;
}
