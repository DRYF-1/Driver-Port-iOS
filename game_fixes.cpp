// Driver: San Francisco (Xbox 360 / XEX) - iOS host hooks (starter template).
// IMPORTANT: The hook addresses from the LEGO Marvel template were removed because
// they are game-specific and NOT valid for Driver: San Francisco.
// Add Driver-SF-specific hooks here after recompilation/code analysis.

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <thread>

#if defined(__APPLE__)
#include <pthread.h>
#include <sched.h>
#endif

namespace {

std::atomic<int> g_target_fps{60};
std::atomic<bool> g_thermal_control{false};
std::atomic<int> g_thermal_state{0};  // 0 nominal .. 3 critical
std::atomic<bool> g_true_fullscreen{false};
std::atomic<float> g_screen_aspect{16.0f / 9.0f};

inline int ClampFps(int fps) {
  if (fps <= 0) return 0;
  if (fps < 30) return 30;
  if (fps > 120) return 120;
  return fps;
}

static void MaybeApplyThermalThrottle() {
  if (!g_thermal_control.load(std::memory_order_relaxed)) return;
  const int state = g_thermal_state.load(std::memory_order_relaxed);
  if (state >= 3) {
    std::this_thread::sleep_for(std::chrono::milliseconds(8));
  } else if (state >= 2) {
    std::this_thread::sleep_for(std::chrono::milliseconds(3));
  } else if (state == 0) {
    // keep room for higher FPS when cool
  }
}

}  // namespace

extern "C" void DriverSFSetTrueFullscreen(bool enabled, float screen_aspect) {
  g_true_fullscreen.store(enabled, std::memory_order_relaxed);
  if (screen_aspect > 0.5f && screen_aspect < 4.0f) {
    g_screen_aspect.store(screen_aspect, std::memory_order_relaxed);
  }
}

extern "C" void DriverSFSetThermalControl(bool enabled, int target_fps) {
  g_thermal_control.store(enabled, std::memory_order_relaxed);
  g_target_fps.store(ClampFps(target_fps), std::memory_order_relaxed);
}

extern "C" void DriverSFSetThermalState(int state) {
  g_thermal_state.store(std::max(0, std::min(state, 3)), std::memory_order_relaxed);
}

// TODO(DriverSF): Add ReXGlue PPC hooks / guest function patches here after you
// generate and inspect the Driver: San Francisco recomp symbols.
// Examples to port from the LEGO template once addresses are known:
// - aspect ratio / camera projection hooks
// - frame pacing / present hook
// - input state hook
// - loading/movie pacing hooks
