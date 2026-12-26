// Metal renderer options Driver: San Francisco uses on every host.
// Tuned for low thermals, low memory bandwidth, and high frame-rate stability on iPhone/iPad.
#pragma once

#include <cstdlib>
#include <string>

namespace driversf {

// Synchronous shader compilation by default so every shader is complete before drawing.
inline constexpr bool kBackgroundByDefault = true;

// Balanced default target frame rate: 60 FPS (2x console smoothness at ~half the GPU power
// of 120 FPS; user can switch to 30 / 60 / 120 / Max anytime in Settings).
inline constexpr int kDefaultTargetFps = 60;

struct MetalTuning {
  bool backgroundShaders = kBackgroundByDefault;
  int targetFps = kDefaultTargetFps;
  int resolutionScale = 1;       // 1 = 1x (720p, cool & fast), 2 = 2x (1440p)
  int anisotropic = 0;           // 0 = Off (saves texture bandwidth), -1 = Game, 2/3 = 2x/4x
  bool readbackResolve = false;  // false eliminates costly synchronous GPU->CPU resolve stalls
  bool gammaUnorm16 = false;     // false uses 8-bit sRGB targets (cuts RT bandwidth in half)
  bool metalFx = true;           // Apple MetalFX spatial upscaling (sharp output at cool 1x cost)
};

// Call before the app initializes so the Metal driver sees all options.
// targetFps:
//   30  -> native console 30 FPS pacing (guest_display_refresh_cap=true, framerate_limit=30)
//   60  -> cool & smooth 60 FPS pacing
//   120 -> unlocked vblank paced at 120 FPS (ProMotion)
//   0   -> uncapped maximum FPS
inline void ConfigureShaders(const MetalTuning& tuning) {
  std::string options = "--async_shader_compilation=";
  options += tuning.backgroundShaders ? "true" : "false";
  options += " --metal_prebuild_stored_pipelines=true";

  // Keep VSync active for paced targets (30/60/120) so the GPU never renders wasted torn frames.
  options += (tuning.targetFps == 0) ? " --metal_allow_tearing=true" : " --metal_allow_tearing=false";

  // High-impact thermal & GPU bandwidth optimizations verified against XeniOS 0761cac:
  // - submit_on_primary_buffer_end=false: batches GPU work per frame (loves Apple TBDR GPUs)
  // - alu_round_toward_zero=false: skips Volition-only software RTZ & duplicate pipeline builds
  // - texture_border_color_frac=false: skips Xbox-1-only getBCF math in every texture fetch
  // - metal_presenter_force_10bpc=false: 8-bit swapchain drawable instead of 10/16-bit
  // - memexport_await_pixel_exports=false: avoids extra CPU-GPU sync stalls
  // - shared_memory_zero_copy=true: zero-copy unified memory on Apple Silicon
  // - texture cache limits (256/512 MB): prevents RAM creep and iOS Jetsam pressure
  options += " --submit_on_primary_buffer_end=false";
  options += " --alu_round_toward_zero=false";
  options += " --texture_border_color_frac=false";
  options += " --metal_presenter_force_10bpc=false";
  options += " --memexport_await_pixel_exports=false";
  options += " --shared_memory_zero_copy=true";
  options += " --texture_cache_memory_limit_soft=256";
  options += " --texture_cache_memory_limit_hard=512";

  options += std::string(" --readback_resolve=") + (tuning.readbackResolve ? "true" : "false");
  options += std::string(" --gamma_render_target_as_unorm16=") + (tuning.gammaUnorm16 ? "true" : "false");
  options += std::string(" --metal_presenter_use_metalfx=") + (tuning.metalFx ? "true" : "false");
  if (tuning.metalFx) {
    options += " --metal_presenter_metalfx_color_processing=0";
    options += " --metal_presenter_metalfx_scale_x=0 --metal_presenter_metalfx_scale_y=0";
  }
  options += " --anisotropic_override=" + std::to_string(tuning.anisotropic);
  options += " --draw_resolution_scale_x=" + std::to_string(tuning.resolutionScale);
  options += " --draw_resolution_scale_y=" + std::to_string(tuning.resolutionScale);

  if (tuning.targetFps == 30) {
    options += " --guest_display_refresh_cap=true --framerate_limit=30";
  } else {
    options += " --guest_display_refresh_cap=false --framerate_limit=" +
               std::to_string(tuning.targetFps);
  }
  if (const char* given = std::getenv("REX_METAL_OPTIONS"); given && *given) {
    options += std::string(" ") + given;
  }
  setenv("REX_METAL_OPTIONS", options.c_str(), 1);
}

inline void ConfigureShaders(bool background = kBackgroundByDefault,
                             int targetFps = kDefaultTargetFps) {
  MetalTuning tuning;
  tuning.backgroundShaders = background;
  tuning.targetFps = targetFps;
  ConfigureShaders(tuning);
}

}  // namespace driversf
