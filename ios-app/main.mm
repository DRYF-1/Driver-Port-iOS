#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <dlfcn.h>
#include <algorithm>
#include <cctype>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <format>
#include <string>
#include <system_error>
#include <vector>

#include <rex/app/title_app.h>
#include <rex/apu/audio_system.h>
#include <rex/logging/log_category.h>
#include <rex/ui/ui_system.h>

#include "driversf_init.h"
#include "arabic_lang.h"
#include "background_shaders.h"
#include "cpu_report.h"
#include "renderer_options.h"
#include "shader_store_seed.h"
#include "game_overlay.h"
#include "game_settings.h"

extern "C" void DriverSFSetThermalControl(bool enabled, int target_fps);
extern "C" void DriverSFSetThermalState(int state);

#include <SDL3/SDL_hints.h>
#define SDL_MAIN_HANDLED 1
#include <SDL3/SDL_main.h>
#include <cstdio>

// Lightweight CADisplayLink target that requests 120 Hz ProMotion on iPhones when targeting >60 FPS,
// and automatically yields back to 60 Hz when thermal control detects warming.
@interface ProMotionBooster : NSObject
@property(nonatomic, strong) CADisplayLink* link;
@property(nonatomic, assign) int requestedFps;
@property(nonatomic, assign) BOOL thermalControl;
- (void)startForTargetFps:(int)targetFps thermalControl:(BOOL)thermalControl;
- (void)refreshThermalState;
- (void)stop;
@end

@implementation ProMotionBooster
- (void)onTick:(CADisplayLink*)sender {
  (void)sender;
}
- (void)startForTargetFps:(int)targetFps thermalControl:(BOOL)thermalControl {
  self.requestedFps = targetFps;
  self.thermalControl = thermalControl;
  [self refreshThermalState];
}
- (void)refreshThermalState {
  const NSProcessInfoThermalState state = NSProcessInfo.processInfo.thermalState;
  const BOOL wantsHighHz = (self.requestedFps == 0 || self.requestedFps >= 120);
  const BOOL cooledDown = (!self.thermalControl || state == NSProcessInfoThermalStateNominal);
  if (!wantsHighHz || !cooledDown) {
    [self stop];
    return;
  }
  if (self.link) {
    return;
  }
  CADisplayLink* dl = [CADisplayLink displayLinkWithTarget:self selector:@selector(onTick:)];
  if (@available(iOS 15.0, *)) {
    dl.preferredFrameRateRange = CAFrameRateRangeMake(60.0f, 120.0f, 120.0f);
  }
  [dl addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
  self.link = dl;
}
- (void)stop {
  [self.link invalidate];
  self.link = nil;
}
@end

@interface StartupErrorController : UIViewController <UIDocumentPickerDelegate>
@property(nonatomic, assign) BOOL dismissed;
@property(nonatomic, assign) BOOL importedGame;
@property(nonatomic, assign) BOOL pickingFolder;
@property(nonatomic, copy) NSString* errorText;
@property(nonatomic, copy) NSString* documentsPath;
@property(nonatomic, strong) UITextView* statusView;
@property(nonatomic, strong) UIButton* importIsoButton;
@property(nonatomic, strong) UIButton* importFolderButton;
@end

@implementation StartupErrorController
- (void)onCopy {
  UIPasteboard.generalPasteboard.string = self.errorText ?: @"";
}
- (void)onClose {
  self.dismissed = YES;
}
- (void)onImportIso {
  self.pickingFolder = NO;
  UIDocumentPickerViewController* picker =
      [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeItem] asCopy:YES];
  picker.delegate = self;
  picker.allowsMultipleSelection = NO;
  [self presentViewController:picker animated:YES completion:nil];
}
- (void)onImportFolder {
  self.pickingFolder = YES;
  UIDocumentPickerViewController* picker =
      [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder] asCopy:NO];
  picker.delegate = self;
  picker.allowsMultipleSelection = NO;
  [self presentViewController:picker animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController*)controller
    didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
  (void)controller;
  NSURL* picked = urls.firstObject;
  if (!picked || self.documentsPath.length == 0) {
    return;
  }
  const BOOL isFolder = self.pickingFolder;
  self.importIsoButton.enabled = NO;
  self.importFolderButton.enabled = NO;
  self.statusView.text = driversf_lang::Tr(
      @"جاري نسخ ملفات اللعبة... يرجى الانتظار وعدم إغلاق التطبيق.",
      @"Copying game files... Please wait and keep the app open.");

  NSString* docsDir = self.documentsPath;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSFileManager* fm = NSFileManager.defaultManager;
    NSError* err = nil;
    BOOL ok = NO;
    const BOOL scoped = [picked startAccessingSecurityScopedResource];
    @try {
      if (isFolder) {
        NSString* destFolder = [docsDir stringByAppendingPathComponent:@"DriverSF"];
        [fm removeItemAtPath:destFolder error:nil];
        // Remove any old .iso so the imported extracted/Arabic folder takes priority.
        for (NSString* item in [fm contentsOfDirectoryAtPath:docsDir error:nil]) {
          if ([item.pathExtension.lowercaseString isEqualToString:@"iso"]) {
            [fm removeItemAtPath:[docsDir stringByAppendingPathComponent:item] error:nil];
          }
        }
        ok = [fm copyItemAtURL:picked toURL:[NSURL fileURLWithPath:destFolder] error:&err];
      } else {
        NSString* destIso = [docsDir stringByAppendingPathComponent:@"DriverSF.iso"];
        [fm removeItemAtPath:destIso error:nil];
        ok = [fm moveItemAtURL:picked toURL:[NSURL fileURLWithPath:destIso] error:&err];
        if (!ok) {
          err = nil;
          ok = [fm copyItemAtURL:picked toURL:[NSURL fileURLWithPath:destIso] error:&err];
        }
      }
    } @finally {
      if (scoped) {
        [picked stopAccessingSecurityScopedResource];
      }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      if (ok) {
        self.importedGame = YES;
        self.dismissed = YES;
      } else {
        self.importIsoButton.enabled = YES;
        self.importFolderButton.enabled = YES;
        self.statusView.text = [NSString stringWithFormat:
            driversf_lang::Tr(@"فشل النسخ:\n%@", @"Import failed:\n%@"),
            err.localizedDescription ?: @"Unknown error"];
      }
    });
  });
}
@end

namespace {

namespace fs = std::filesystem;

// What installing the shipped shader store did, logged once logging is up.
std::vector<std::string> g_shader_store_seeding;

std::string Lowercase(std::string s) {
  std::transform(s.begin(), s.end(), s.begin(),
                 [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  return s;
}

bool HasDefaultXex(const fs::path& dir) {
  std::error_code ec;
  if (!fs::is_directory(dir, ec)) {
    return false;
  }
  for (const auto& entry : fs::directory_iterator(dir, ec)) {
    if (entry.is_regular_file(ec) && Lowercase(entry.path().filename().string()) == "default.xex") {
      return true;
    }
  }
  return false;
}

std::string FindGameRoot(const std::string& documents) {
  std::error_code ec;
  const fs::path root(documents);
  const fs::path preferredIso = root / "DriverSF.iso";
  if (fs::is_regular_file(preferredIso, ec)) {
    return preferredIso.string();
  }
  for (const auto& entry : fs::directory_iterator(root, ec)) {
    if (entry.is_regular_file(ec) && Lowercase(entry.path().extension().string()) == ".iso") {
      return entry.path().string();
    }
  }
  const fs::path extractedFolder = root / "DriverSF";
  if (HasDefaultXex(extractedFolder)) {
    return extractedFolder.string();
  }
  if (HasDefaultXex(root)) {
    return root.string();
  }
  return preferredIso.string();
}

int SavedTargetFps() {
  NSString* stored = [NSUserDefaults.standardUserDefaults stringForKey:@"ReXGlue.gpu.frame_limit"];
  if (!stored || stored.length == 0) {
    return driversf::kDefaultTargetFps;
  }
  const int val = stored.intValue;
  if (val == 0 || val == 30 || val == 60 || val == 120) {
    return val;
  }
  return driversf::kDefaultTargetFps;
}

BOOL SavedThermalControl() {
  id stored = [NSUserDefaults.standardUserDefaults objectForKey:@"DriverSF.ThermalControl"];
  return stored ? [stored boolValue] : YES;
}

driversf::MetalTuning SavedMetalTuning(int targetFps) {
  driversf::MetalTuning tuning;
  tuning.backgroundShaders = background_shaders::Enabled(driversf::kBackgroundByDefault);
  tuning.targetFps = targetFps;

  NSUserDefaults* defs = NSUserDefaults.standardUserDefaults;
  if (NSString* res = [defs stringForKey:@"ReXGlue.gpu.resolution_scale_x"]; res.length > 0) {
    const int scale = res.intValue;
    if (scale == 1 || scale == 2) {
      tuning.resolutionScale = scale;
    }
  }
  if (NSString* af = [defs stringForKey:@"ReXGlue.gpu.anisotropic_override"]; af.length > 0) {
    const int val = af.intValue;
    if (val >= -1 && val <= 5) {
      tuning.anisotropic = val;
    }
  }
  if (NSString* rb = [defs stringForKey:@"ReXGlue.gpu.xenos.readback_resolve"]; rb.length > 0) {
    tuning.readbackResolve = ![rb isEqualToString:@"none"];
  }
  if (NSString* gm = [defs stringForKey:@"ReXGlue.gpu.xenos.gamma_render_target_as_unorm16"];
      gm.length > 0) {
    tuning.gammaUnorm16 = [gm isEqualToString:@"true"];
  }
  id storedMetalFx = [defs objectForKey:@"DriverSF.MetalFX"];
  tuning.metalFx = storedMetalFx ? [storedMetalFx boolValue] : YES;
  return tuning;
}

class DriverSFApp final : public rex::app::TitleApp {
 public:
  explicit DriverSFApp(const driversf::MetalTuning& tuning)
      : TitleApp("driversf", kPPCImageConfig) {
    driversf::ConfigureShaders(tuning);
  }

  std::string lastError;

 protected:
  rex::Result<void> OnTitleLaunch(rex::kernel::TitleRuntime& title) override {
    for (const std::string& line : g_shader_store_seeding) {
      REXLOG_INFO("Shader store: {}", line);
    }
    return TitleApp::OnTitleLaunch(title);
  }

  void ReportError(std::string_view message) override {
    if (!lastError.empty()) {
      lastError += "\n";
    }
    lastError.append(message.data(), message.size());
    rex::app::TitleApp::ReportError(message);
  }
};

// Pre-loads bundled runtime module dylibs using NSBundle.mainBundle.privateFrameworksPath
// so hosts like LiveContainer (where @executable_path points to the host container) can
// resolve dynamically loaded ReXGlue modules reliably.
std::string PreloadRuntimeModules() {
  NSString* frameworksDir = NSBundle.mainBundle.privateFrameworksPath;
  if (!frameworksDir || frameworksDir.length == 0) {
    return {};
  }
  NSArray<NSString*>* modules = @[
    @"librexfilesystem.dylib",
    @"librexhid.dylib",
    @"librexapu.dylib",
    @"librexui.dylib",
    @"librexgpu.dylib",
    @"librexapu-sdl3.dylib",
    @"librexhid-sdl3.dylib",
    @"librexui-sdl3.dylib",
    @"librexapu-remoteio.dylib",
  ];
  std::string diag;
  for (NSString* name in modules) {
    NSString* fullPath = [frameworksDir stringByAppendingPathComponent:name];
    if (![NSFileManager.defaultManager fileExistsAtPath:fullPath]) {
      continue;
    }
    if (!dlopen(fullPath.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL)) {
      const char* err = dlerror();
      diag += std::string(name.UTF8String) + ": " + (err ? err : "dlopen failed") + "\n";
    }
  }
  if (@available(iOS 26.0, *)) {
    NSString* metalPath = [frameworksDir stringByAppendingPathComponent:@"librexgpu-xenos-metal.dylib"];
    if ([NSFileManager.defaultManager fileExistsAtPath:metalPath]) {
      if (!dlopen(metalPath.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL)) {
        const char* err = dlerror();
        diag += std::string("librexgpu-xenos-metal.dylib: ") + (err ? err : "dlopen failed") + "\n";
      }
    }
  }
  return diag;
}

bool ShowBlockingStartupError(NSString* title, NSString* body, NSString* importDocsPath = nil) {
  UIWindow* errWindow = nil;
  if (@available(iOS 13.0, *)) {
    for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
      if ([scene isKindOfClass:[UIWindowScene class]]) {
        errWindow = [[UIWindow alloc] initWithWindowScene:(UIWindowScene*)scene];
        break;
      }
    }
  }
  if (!errWindow) {
    errWindow = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
  }
  errWindow.windowLevel = UIWindowLevelAlert + 5.0;

  StartupErrorController* vc = [StartupErrorController new];
  vc.errorText = [NSString stringWithFormat:@"%@\n\n%@", title, body];
  vc.documentsPath = importDocsPath;
  vc.view.backgroundColor = [UIColor colorWithRed:0.08 green:0.09 blue:0.12 alpha:1.0];

  UILabel* titleLabel = [UILabel new];
  titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
  titleLabel.text = title;
  titleLabel.textColor = UIColor.whiteColor;
  titleLabel.font = [UIFont boldSystemFontOfSize:20.0];
  titleLabel.numberOfLines = 0;

  UITextView* textView = [UITextView new];
  textView.translatesAutoresizingMaskIntoConstraints = NO;
  textView.text = body;
  textView.textColor = [UIColor colorWithWhite:0.92 alpha:1.0];
  textView.backgroundColor = [UIColor colorWithWhite:0.14 alpha:1.0];
  textView.font = [UIFont monospacedSystemFontOfSize:13.0 weight:UIFontWeightRegular];
  textView.editable = NO;
  textView.layer.cornerRadius = 12.0;
  vc.statusView = textView;

  UIStackView* btnStack = [UIStackView new];
  btnStack.translatesAutoresizingMaskIntoConstraints = NO;
  btnStack.axis = UILayoutConstraintAxisHorizontal;
  btnStack.spacing = 10.0;
  btnStack.distribution = UIStackViewDistributionFillEqually;

  auto makeButton = ^UIButton*(NSString* label, UIColor* bg, SEL action) {
    UIButton* btn = [UIButton buttonWithType:UIButtonTypeSystem];
    [btn setTitle:label forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont boldSystemFontOfSize:14.0];
    btn.titleLabel.adjustsFontSizeToFitWidth = YES;
    btn.backgroundColor = bg;
    [btn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    btn.layer.cornerRadius = 10.0;
    [btn addTarget:vc action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
  };

  if (importDocsPath.length > 0) {
    UIButton* isoBtn = makeButton(driversf_lang::Tr(@"استيراد ملف ISO", @"Import ISO"),
                                  [UIColor colorWithRed:0.12 green:0.62 blue:0.30 alpha:1.0],
                                  @selector(onImportIso));
    UIButton* folderBtn = makeButton(driversf_lang::Tr(@"استيراد مجلد معرّب", @"Import Folder"),
                                     [UIColor colorWithRed:0.18 green:0.48 blue:0.92 alpha:1.0],
                                     @selector(onImportFolder));
    vc.importIsoButton = isoBtn;
    vc.importFolderButton = folderBtn;
    [btnStack addArrangedSubview:isoBtn];
    [btnStack addArrangedSubview:folderBtn];
  } else {
    UIButton* copyBtn = makeButton(driversf_lang::Tr(@"نسخ الخطأ", @"Copy Error"),
                                   [UIColor colorWithRed:0.18 green:0.48 blue:0.92 alpha:1.0],
                                   @selector(onCopy));
    [btnStack addArrangedSubview:copyBtn];
  }
  UIButton* closeBtn = makeButton(driversf_lang::Tr(@"إغلاق", @"Close"),
                                  [UIColor colorWithWhite:0.25 alpha:1.0],
                                  @selector(onClose));
  [btnStack addArrangedSubview:closeBtn];

  [vc.view addSubview:titleLabel];
  [vc.view addSubview:textView];
  [vc.view addSubview:btnStack];

  UILayoutGuide* safe = vc.view.safeAreaLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [titleLabel.topAnchor constraintEqualToAnchor:safe.topAnchor constant:16.0],
    [titleLabel.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20.0],
    [titleLabel.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20.0],

    [textView.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:12.0],
    [textView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20.0],
    [textView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20.0],
    [textView.bottomAnchor constraintEqualToAnchor:btnStack.topAnchor constant:-14.0],

    [btnStack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20.0],
    [btnStack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20.0],
    [btnStack.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-16.0],
    [btnStack.heightAnchor constraintEqualToConstant:46.0],
  ]];

  errWindow.rootViewController = vc;
  [errWindow makeKeyAndVisible];

  while (!vc.dismissed) {
    @autoreleasepool {
      [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
  }
  const bool didImport = vc.importedGame;
  errWindow.hidden = YES;
  return didImport;
}

void AppendGraphicsDriver(std::vector<std::string>& settings, int targetFps) {
  const bool asyncShaders = background_shaders::Enabled(driversf::kBackgroundByDefault);
  settings.emplace_back("--gpu.xenos.store_shaders=true");
  settings.emplace_back(asyncShaders ? "--gpu.xenos.async_shader_compilation=true"
                                     : "--gpu.xenos.async_shader_compilation=false");
  settings.emplace_back("--gpu.frame_limit=" + std::to_string(targetFps));
  settings.emplace_back("--gpu.xenos.gamma_render_target_as_unorm16=false");

  NSString* metal = [NSBundle.mainBundle.privateFrameworksPath
      stringByAppendingPathComponent:@"librexgpu-xenos-metal.dylib"];
  const char* choice = std::getenv("DRIVERSF_GPU");
  const bool vulkan = choice && std::string(choice) == "vulkan";
  bool canUseMetal = false;
  if (@available(iOS 26.0, *)) {
    canUseMetal = !vulkan && [NSFileManager.defaultManager fileExistsAtPath:metal];
  }
  if (canUseMetal) {
    settings.emplace_back("--gpu.driver=metal");
    return;
  }
  for (const char* setting : {
           "--gpu.driver=vulkan",
           "--gpu.vulkan.async_skip_incomplete_frames=true",
           "--gpu.vulkan.submit_on_primary_buffer_end=false",
           "--gpu.xenos.readback_memexport=false",
           "--gpu.anisotropic_override=0",
       }) {
    settings.emplace_back(setting);
  }
}

}  // namespace

int DriverSFMain(int argc, char** argv) {
  @autoreleasepool {
    NSURL* documents = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory
                                                            inDomains:NSUserDomainMask].firstObject;
    const char* path = documents.fileSystemRepresentation;
    if (!path) {
      NSLog(@"Driver SF could not find the app's Documents directory.");
      return 1;
    }

    const std::string bootLogPath = std::string(path) + "/lc_boot.log";
    if (FILE* bf = std::fopen(bootLogPath.c_str(), "a")) {
      std::fprintf(bf, "[stage 2] Entered DriverSFMain (inside UIApplicationMain)\n");
      std::fclose(bf);
    }

    UIApplication.sharedApplication.idleTimerDisabled = YES;

    const int targetFps = SavedTargetFps();
    const BOOL thermalControl = SavedThermalControl();
    DriverSFSetThermalControl(thermalControl, targetFps);
    DriverSFSetThermalState(static_cast<int>(NSProcessInfo.processInfo.thermalState));

    ProMotionBooster* booster = [ProMotionBooster new];
    [booster startForTargetFps:targetFps thermalControl:thermalControl];

    id thermalObserver = [NSNotificationCenter.defaultCenter
        addObserverForName:NSProcessInfoThermalStateDidChangeNotification
                    object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification*) {
                  const NSProcessInfoThermalState state = NSProcessInfo.processInfo.thermalState;
                  DriverSFSetThermalState(static_cast<int>(state));
                  booster.thermalControl = SavedThermalControl();
                  [booster refreshThermalState];
                }];

    const std::string root(path);
    std::string gameRoot = FindGameRoot(root);
    NSLog(@"Driver SF game root: %s (target FPS: %d)", gameRoot.c_str(), targetFps);

    // Pre-load runtime modules from NSBundle.mainBundle.privateFrameworksPath for LiveContainer.
    const std::string preloadDiag = PreloadRuntimeModules();
    if (FILE* bf = std::fopen(bootLogPath.c_str(), "a")) {
      std::fprintf(bf, "[stage 3] gameRoot=%s preloadDiag=%s\n",
                   gameRoot.c_str(), preloadDiag.empty() ? "ok" : preloadDiag.c_str());
      std::fclose(bf);
    }

    std::error_code existsEc;
    if (!fs::exists(gameRoot, existsEc)) {
      std::string filesList;
      std::error_code dirEc;
      for (const auto& entry : fs::directory_iterator(root, dirEc)) {
        filesList += " - " + entry.path().filename().string() + "\n";
      }
      if (filesList.empty()) {
        filesList = " (empty)\n";
      }
      NSString* msg = [NSString stringWithFormat:
          driversf_lang::Tr(@"لم يتم العثور على ملف اللعبة!\n\n"
               @"انسخ ملف DriverSF.iso (أو مجلد DriverSF الذي يحتوي على Default.xex) داخل مجلد Documents للتطبيق.\n"
               @"في LiveContainer: اضغط مطوّلاً على التطبيق ← Open Data Folder ← Documents.\n\n"
               @"المسار المفحوص:\n%s\n\nالملفات الموجودة حالياً:\n%s",
               @"Game files not found!\n\n"
               @"Copy DriverSF.iso (or extracted DriverSF/ folder with Default.xex) into the app's Documents folder.\n"
               @"In LiveContainer: long-press the app -> Open Data Folder -> Documents.\n\n"
               @"Checked Documents path:\n%s\n\nCurrent contents:\n%s"),
          root.c_str(), filesList.c_str()];
      const bool imported = ShowBlockingStartupError(
          driversf_lang::Tr(@"ملفات اللعبة غير موجودة", @"Missing Game Files"), msg,
          [NSString stringWithUTF8String:root.c_str()]);
      if (imported) {
        gameRoot = FindGameRoot(root);
      }
      if (!fs::exists(gameRoot, existsEc)) {
        [NSNotificationCenter.defaultCenter removeObserver:thermalObserver];
        [booster stop];
        return 1;
      }
    }

    std::vector<std::string> settings{
        "--app.root=" + root,
        "--title.game_root=" + gameRoot,
        // ReXGlue defaults to "cocoa" on Apple platforms (TARGET_OS_MAC is 1 on iOS too).
        // Force SDL3's UIKit video driver so LiveContainer gets a real UIWindow.
        "--ui.sdl.video_driver=uikit",
        "--apu.driver=remoteio",
        "--hid.shared_pads=true",
    };
    AppendGraphicsDriver(settings, targetFps);
    AppendGraphicsPreferences(settings);
    for (int i = 1; i < argc; ++i) {
      settings.emplace_back(argv[i]);
    }
    {
      const auto start = std::chrono::steady_clock::now();
      g_shader_store_seeding = shader_store::SeedFromBundle();
      g_shader_store_seeding.push_back(std::format(
          "seeding took {} ms", std::chrono::duration_cast<std::chrono::milliseconds>(
                                    std::chrono::steady_clock::now() - start)
                                    .count()));
    }
    // Force SDL3 to use UIKit on iOS/LiveContainer, not the macOS Cocoa backend.
    // Tune MoltenVK for lower overhead and higher FPS on Apple Silicon / iOS.
    setenv("MVK_CONFIG_SYNCHRONOUS_QUEUE_SUBMITS", "0", 0);
    setenv("MVK_CONFIG_PREFILL_METAL_COMMAND_BUFFERS", "1", 0);
    setenv("MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS", "1", 0);
    setenv("MVK_CONFIG_FAST_MATH_ENABLED", "1", 0);
    setenv("MVK_CONFIG_RESUME_LOST_DEVICE", "1", 0);
    setenv("MVK_CONFIG_LOG_LEVEL", "1", 0);
    setenv("MVK_CONFIG_PERFORMANCE_TRACKING", "0", 0);
    setenv("MVK_CONFIG_TRACE_VULKAN_CALLS", "0", 0);
    SDL_SetHint(SDL_HINT_VIDEO_DRIVER, "uikit");
    SDL_SetHint(SDL_HINT_ORIENTATIONS, "LandscapeLeft LandscapeRight");
    DriverSFApp game(SavedMetalTuning(targetFps));
    if (auto initRes = game.Init(rex::CLIArgList::Parse(settings)); initRes) {
      GameOverlay* overlay = nil;
      if (const auto window = game.GetUI().GetNativeWindow();
          window && window->type == rex::NativeWindow::Type::kUIKit) {
        UIWindow* uiWindow = (__bridge UIWindow*)window->window;
        overlay = [[GameOverlay alloc] initWithGraphics:game.GetGraphics()];
        overlay.frame = uiWindow.bounds;
        [uiWindow addSubview:overlay];
      }
      if (auto launchRes = game.LaunchTitle(); launchRes) {
        auto audioReport = std::chrono::steady_clock::now();
        uint64_t audioUnderruns = 0;
        while (game.RunFrame()) {
          @autoreleasepool {
            [overlay refresh];
          }
          if (const auto now = std::chrono::steady_clock::now();
              now - audioReport >= std::chrono::seconds(15)) {
            const rex::apu::AudioStats stats = game.GetAudio().GetStats();
            if (stats.underruns != audioUnderruns) {
              REXLOG_INFO("Audio: {} empty stream periods in the last 15 s; {} streams, {} frames "
                          "queued, latency {} us",
                          stats.underruns - audioUnderruns, stats.open_streams,
                          stats.queued_frames, stats.latency_us);
              audioUnderruns = stats.underruns;
            }
            audioReport = now;
          }
        }
      } else {
        std::string errText = "LaunchTitle() failed.\nGame root: " + gameRoot + "\n";
        if (!game.lastError.empty()) {
          errText += "\n" + game.lastError + "\n";
        }
        if (!preloadDiag.empty()) {
          errText += "\nModule preload:\n" + preloadDiag;
        }
        NSString* nsErr = [NSString stringWithUTF8String:errText.c_str()];
        ShowBlockingStartupError(driversf_lang::Tr(@"فشل تشغيل اللعبة", @"Failed to Launch Game"), nsErr ?: @"LaunchTitle failed");
      }
      [overlay disconnect];
    } else {
      std::string errText = "Init() failed.\nDocuments: " + root + "\nGame root: " + gameRoot + "\n";
      if (!game.lastError.empty()) {
        errText += "\n" + game.lastError + "\n";
      }
      if (!preloadDiag.empty()) {
        errText += "\nModule preload:\n" + preloadDiag;
      }
      NSString* nsErr = [NSString stringWithUTF8String:errText.c_str()];
      ShowBlockingStartupError(driversf_lang::Tr(@"فشل تهيئة المحرك", @"Engine Initialization Failed"), nsErr ?: @"Init failed");
    }
    [NSNotificationCenter.defaultCenter removeObserver:thermalObserver];
    [booster stop];
    return game.Shutdown();
  }
}

int main(int argc, char** argv) {
  @autoreleasepool {
    NSString* docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (docs) {
      NSString* logPath = [docs stringByAppendingPathComponent:@"lc_boot.log"];
      std::freopen(logPath.fileSystemRepresentation, "w", stderr);
      std::setvbuf(stderr, nullptr, _IOLBF, 0);
      std::fprintf(stderr, "[stage 1] Entered main(), bundle=%s\n",
                   NSBundle.mainBundle.bundlePath.fileSystemRepresentation);
      std::fflush(stderr);
    }
    return SDL_RunApp(argc, argv, DriverSFMain, nullptr);
  }
}
