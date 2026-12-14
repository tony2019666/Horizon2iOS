// SPDX-License-Identifier: GPL-3.0-only
// Modified for phone vibration and thumb-friendly pedal input, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

// fh2 iOS touch controls: a racing-first UIKit overlay on top of SDL's view.
//
// Left thumb: floating steering stick (spawns under the thumb in the lower-left)
// plus a small D-pad for menus. Right thumb: large GAS (RT) and BRAKE (LT)
// pedals with the A/B/X/Y diamond above them. Shoulders/Back/Start along the
// top. Dragging on empty space elsewhere moves the camera (right stick).
// Touch capture and look-delta handling follow Theft4's overlay (itself adapted
// from XeniOS, BSD-3-Clause).
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#include <mach/mach.h>
#include <math.h>
#include <string.h>
#include <sys/resource.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <atomic>
#include <mutex>
#include <optional>

#include <dlfcn.h>

#include <SDL3/SDL.h>
#include <rex/settings_registry.h>

// Guest frame rate, set by the app's frame loop (main.mm); -1 until the first frame.
extern "C" std::atomic<float> rex_fps_guest{-1.0f};

#include "fh2_touch_bridge.h"
#ifndef FH2_DUO_OPTIONS
#define FH2_DUO_OPTIONS 0
#endif
#if FH2_DUO_OPTIONS
#include "game_settings.h"
#include "duo_options.h"
#endif
// The upstream build only links UIKit feedback. Enable game vibration when
// the extra source file and Core Haptics framework are linked into fh2.
#ifndef FH2_LAYERED_HAPTICS
#define FH2_LAYERED_HAPTICS 0
#endif
#if FH2_LAYERED_HAPTICS
#include "haptics/FH2Haptic.h"
#else
static inline void Fh2HapticAttach(SDL_VirtualJoystickDesc*) {}
static inline void Fh2HapticCleanup(void*) {}
static inline void Fh2HapticStop() {}
static constexpr bool Fh2HapticAvailable() { return false; }
static constexpr bool Fh2HapticEnabled() { return false; }
static inline void Fh2HapticSetEnabled(bool) {}
#endif

// A function of the direct Metal driver, or null when the app runs on Vulkan. The driver is a
// module the runtime loads, so its functions are found by name.
template <typename Function>
static Function MetalFunction(const char* name) {
  static void* const driver = [] {
    NSString* path = [NSBundle.mainBundle.privateFrameworksPath
        stringByAppendingPathComponent:@"librexgpu-xenos-metal.dylib"];
    // Only a handle to the copy the runtime already loaded.
    return dlopen(path.fileSystemRepresentation, RTLD_NOLOAD | RTLD_LAZY);
  }();
  return driver ? reinterpret_cast<Function>(dlsym(driver, name)) : nullptr;
}

static NSString* const kStretchToFillPreference = @"FH2StretchToFill";
static BOOL Fh2StretchToFillEnabled() {
  NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
  return [defaults objectForKey:kStretchToFillPreference] == nil ||
         [defaults boolForKey:kStretchToFillPreference];
}

static void Fh2ApplyStretchToFill(BOOL enabled) {
  if (const auto setFill = MetalFunction<bool (*)(bool)>("RexMetalSetFillDisplay")) {
    setFill(enabled);
  }
}

// Share of the time since the last sample that the GPU spent on the game's work.
static std::optional<double> GpuBusyPercent(CFTimeInterval now) {
  static uint64_t lastBusy;
  static CFTimeInterval lastAt;
  const auto busyNanoseconds = MetalFunction<uint64_t (*)()>("RexMetalGpuBusyNanoseconds");
  if (!busyNanoseconds) {
    return std::nullopt;
  }
  const uint64_t busy = busyNanoseconds();
  std::optional<double> percent;
  if (lastAt > 0 && now > lastAt && busy >= lastBusy) {
    percent = std::clamp(double(busy - lastBusy) / ((now - lastAt) * 1e7), 0.0, 100.0);
  }
  lastBusy = busy;
  lastAt = now;
  return percent;
}

static std::optional<double> ProcessCPUSeconds() {
  rusage usage{};
  if (getrusage(RUSAGE_SELF, &usage) != 0) {
    return std::nullopt;
  }
  return double(usage.ru_utime.tv_sec) + double(usage.ru_stime.tv_sec) +
         (double(usage.ru_utime.tv_usec) + double(usage.ru_stime.tv_usec)) / 1e6;
}

static std::optional<double> ProcessMemoryGiB() {
  task_vm_info_data_t info{};
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) !=
          KERN_SUCCESS ||
      count < TASK_VM_INFO_REV1_COUNT) {
    return std::nullopt;
  }
  return double(info.phys_footprint) / (1024.0 * 1024.0 * 1024.0);
}

// ---- bridge storage ---------------------------------------------------------
// The overlay's state goes to the game through an SDL virtual gamepad, which the runtime's input
// driver reads like any controller. All of this runs on the main thread.
static SDL_JoystickID g_virtualID;
static SDL_Joystick* g_stick;
static fh2_touch_pad g_touch_state;
static uint32_t g_touch_packet = 1;

static void Fh2ConnectGamepad(void) {
  if (g_stick) return;
  SDL_VirtualJoystickDesc description;
  SDL_INIT_INTERFACE(&description);
  description.type = SDL_JOYSTICK_TYPE_GAMEPAD;
  description.naxes = SDL_GAMEPAD_AXIS_COUNT;
  description.nbuttons = SDL_GAMEPAD_BUTTON_COUNT;
  description.name = "Forza Horizon 2 Touch Gamepad";
  Fh2HapticAttach(&description);
  g_virtualID = SDL_AttachVirtualJoystick(&description);
  if (g_virtualID) {
    g_stick = SDL_OpenJoystick(g_virtualID);
  }
  if (!g_stick) {
    NSLog(@"[fh2 touch] could not open the touch gamepad: %s", SDL_GetError());
    if (g_virtualID) SDL_DetachVirtualJoystick(g_virtualID);
    else Fh2HapticCleanup(nullptr);
    g_virtualID = 0;
    return;
  }
  SDL_SetJoystickVirtualAxis(g_stick, SDL_GAMEPAD_AXIS_LEFT_TRIGGER, SDL_JOYSTICK_AXIS_MIN);
  SDL_SetJoystickVirtualAxis(g_stick, SDL_GAMEPAD_AXIS_RIGHT_TRIGGER, SDL_JOYSTICK_AXIS_MIN);
  SDL_UpdateJoysticks();
}

extern "C" void fh2_touch_store(fh2_touch_pad state) {
  if (memcmp(&state, &g_touch_state, sizeof(state)) == 0) {
    return;
  }
  g_touch_state = state;
  ++g_touch_packet;
  if (!g_stick) {
    return;
  }
  static const struct { uint16_t bit; SDL_GamepadButton button; } kButtons[] = {
      {0x1000, SDL_GAMEPAD_BUTTON_SOUTH}, {0x2000, SDL_GAMEPAD_BUTTON_EAST},
      {0x4000, SDL_GAMEPAD_BUTTON_WEST}, {0x8000, SDL_GAMEPAD_BUTTON_NORTH},
      {0x0100, SDL_GAMEPAD_BUTTON_LEFT_SHOULDER}, {0x0200, SDL_GAMEPAD_BUTTON_RIGHT_SHOULDER},
      {0x0020, SDL_GAMEPAD_BUTTON_BACK}, {0x0010, SDL_GAMEPAD_BUTTON_START},
      {0x0040, SDL_GAMEPAD_BUTTON_LEFT_STICK}, {0x0080, SDL_GAMEPAD_BUTTON_RIGHT_STICK},
      {0x0001, SDL_GAMEPAD_BUTTON_DPAD_UP}, {0x0002, SDL_GAMEPAD_BUTTON_DPAD_DOWN},
      {0x0004, SDL_GAMEPAD_BUTTON_DPAD_LEFT}, {0x0008, SDL_GAMEPAD_BUTTON_DPAD_RIGHT},
  };
  for (const auto& entry : kButtons) {
    SDL_SetJoystickVirtualButton(g_stick, entry.button, (state.buttons & entry.bit) != 0);
  }
  // The pad's values are XInput's: up is positive and a trigger runs 0 to 255.
  const auto down = [](int16_t up) { return Sint16(up == INT16_MIN ? INT16_MAX : -up); };
  const auto trigger = [](uint8_t value) { return Sint16(SDL_JOYSTICK_AXIS_MIN + value * 257); };
  SDL_SetJoystickVirtualAxis(g_stick, SDL_GAMEPAD_AXIS_LEFTX, state.lx);
  SDL_SetJoystickVirtualAxis(g_stick, SDL_GAMEPAD_AXIS_LEFTY, down(state.ly));
  SDL_SetJoystickVirtualAxis(g_stick, SDL_GAMEPAD_AXIS_RIGHTX, state.rx);
  SDL_SetJoystickVirtualAxis(g_stick, SDL_GAMEPAD_AXIS_RIGHTY, down(state.ry));
  SDL_SetJoystickVirtualAxis(g_stick, SDL_GAMEPAD_AXIS_LEFT_TRIGGER, trigger(state.left_trigger));
  SDL_SetJoystickVirtualAxis(g_stick, SDL_GAMEPAD_AXIS_RIGHT_TRIGGER, trigger(state.right_trigger));
}

extern "C" fh2_touch_pad fh2_touch_load(uint32_t* packet) {
  if (packet) *packet = g_touch_packet;
  return g_touch_state;
}

// The mute button changes the runtime's live audio setting and remembers the choice.
static NSString* const kMutedPreference = @"FH2AudioMuted";

extern "C" int fh2_audio_is_muted(void) {
  return [NSUserDefaults.standardUserDefaults boolForKey:kMutedPreference] ? 1 : 0;
}

static void Fh2ApplyMute(BOOL muted) {
  (void)rex::GetSettingsRegistry().SetText("apu.mute", muted ? "true" : "false");
}

extern "C" int fh2_audio_toggle_mute(void) {
  const BOOL muted = !fh2_audio_is_muted();
  [NSUserDefaults.standardUserDefaults setBool:muted forKey:kMutedPreference];
  Fh2ApplyMute(muted);
  return muted ? 1 : 0;
}

// ---- layout -----------------------------------------------------------------
// Normalised to the safe area: x/w are fractions of its width, y/h of its height.
enum ControlKind { kButton, kTrigger, kPedalGas, kPedalBrake };
typedef struct {
  const char* label;
  CGFloat x, y, w, h;
  uint16_t button;
  int kind;
  uint32_t tint;  // 0xRRGGBB border, 0 = white
} PadControl;

static const PadControl kControls[] = {
    // Right thumb: pedals and face buttons.
    {"GAS", .875, .44, .105, .48, 0, kPedalGas, 0x4CD964},
    {"BRAKE", .755, .60, .105, .32, 0, kPedalBrake, 0xFF3B30},
    {"Y", .785, .11, .060, .105, 0x8000, kButton, 0xFFCC00},
    {"X", .728, .245, .060, .105, 0x4000, kButton, 0x0A84FF},
    {"B", .842, .245, .060, .105, 0x2000, kButton, 0xFF3B30},
    {"A", .785, .38, .060, .105, 0x1000, kButton, 0x4CD964},
    // Shoulders and system buttons. LB and L3 sit right of the statistics in the top left corner.
    {"LB", .165, .04, .090, .100, 0x0100, kButton, 0},
    {"RB", .890, .04, .090, .100, 0x0200, kButton, 0},
    {"BACK", .395, .035, .085, .095, 0x0020, kButton, 0},
    {"START", .520, .035, .085, .095, 0x0010, kButton, 0},
    {"L3", .270, .04, .055, .095, 0x0040, kButton, 0},
    {"R3", .655, .04, .055, .095, 0x0080, kButton, 0},
    // D-pad (menus, rewind, telemetry).
    {"▲", .185, .20, .055, .095, 0x0001, kButton, 0},
    {"▼", .185, .40, .055, .095, 0x0002, kButton, 0},
    {"◀", .130, .30, .055, .095, 0x0004, kButton, 0},
    {"▶", .240, .30, .055, .095, 0x0008, kButton, 0},
};
static const NSInteger kControlCount = sizeof(kControls) / sizeof(kControls[0]);

// Floating steering stick lives in this region (fractions of the safe area).
static const CGFloat kSteerMaxX = .45, kSteerMinY = .50;
// Stick radius as a fraction of the safe-area height.
static const CGFloat kStickRadius = .17;
static const NSInteger kCaptureLook = -1, kCaptureStick = -2, kApproachGas = -3;
static const NSInteger kGasIndex = 0;

// A thumb can extend across the printed border while its center lies outside.
// Clamp unreliable radius estimates and make the release region larger than
// the entry region. The contact remains tied to the original finger.
static CGFloat GasReach(UITouch* touch, BOOL held) {
  CGFloat radius = touch.majorRadius;
  if (!std::isfinite(radius) || radius < 0) radius = 0;
  const CGFloat reach = std::clamp<CGFloat>(radius + 5, 18, 38);
  return held ? MAX(36, reach + 14) : reach;
}

static UIColor* Tint(uint32_t rgb, CGFloat alpha) {
  if (!rgb) return [UIColor colorWithWhite:1 alpha:alpha];
  return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                         green:((rgb >> 8) & 0xFF) / 255.0
                          blue:(rgb & 0xFF) / 255.0
                         alpha:alpha];
}

static UIButton* OverlayButton(NSString* title, NSString* accessibilityLabel) {
  UIButton* button = [UIButton buttonWithType:UIButtonTypeSystem];
  [button setTitle:title forState:UIControlStateNormal];
  [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
  button.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightBold];
  button.layer.borderWidth = 2;
  button.layer.cornerRadius = 8;
  button.accessibilityLabel = accessibilityLabel;
  return button;
}

static void UpdateOverlayButton(UIButton* button, BOOL enabled) {
  button.backgroundColor = enabled ? Tint(0x0A84FF, .58) : [UIColor colorWithWhite:0 alpha:.40];
  button.layer.borderColor = enabled ? Tint(0x0A84FF, .85).CGColor :
                                       [UIColor colorWithWhite:1 alpha:.6].CGColor;
  button.accessibilityValue = enabled ? @"On" : @"Off";
}

static NSString* Percentage(std::optional<double> value) {
  return value ? [NSString stringWithFormat:@"%.0f%%", std::clamp(*value, 0.0, 100.0)] : @"—";
}

static NSString* ThermalLabel(NSProcessInfoThermalState state) {
  switch (state) {
    case NSProcessInfoThermalStateNominal:
      return @"Normal";
    case NSProcessInfoThermalStateFair:
      return @"Warm";
    case NSProcessInfoThermalStateSerious:
      return @"Hot";
    case NSProcessInfoThermalStateCritical:
      return @"Critical";
  }
  return @"—";
}

@interface Fh2TouchControls : UIView <UIGestureRecognizerDelegate>
@end

@implementation Fh2TouchControls {
  NSMutableArray<UILabel*>* _labels;
  NSMapTable<UITouch*, NSNumber*>* _captures;
  UIView* _stickBase;
  UIView* _stickKnob;
  CGPoint _stickRest;    // resting centre (drawn when idle)
  CGPoint _stickCenter;  // centre of the active stick
  NSTimer* _timer;
  CGPoint _lookDelta;
  int16_t _lookX, _lookY;
  CFTimeInterval _lastTick;
  uint16_t _lastButtons;
  UIImpactFeedbackGenerator* _haptic;
  UILabel* _stats;
  CFTimeInterval _performanceShownAt;
  std::optional<double> _previousCPUSeconds;
  UILabel* _mute;  // game audio on/off (not a pad button)
  UIButton* _fill;
  UIButton* _touchToggle;
  UIButton* _rumble;
  UIButton* _options;
  UIView* _settings;
  unsigned _requestedRate;
  UITapGestureRecognizer* _revealButtonsGesture;
  NSTimer* _hideButtonsTimer;
  BOOL _controllerConnected;
  BOOL _touchControlsVisible;
}

- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.multipleTouchEnabled = YES;
    self.backgroundColor = UIColor.clearColor;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _captures = [NSMapTable strongToStrongObjectsMapTable];
    _labels = [NSMutableArray new];
    for (NSInteger i = 0; i < kControlCount; ++i) {
      const PadControl& c = kControls[i];
      UILabel* label = [UILabel new];
      label.text = [NSString stringWithUTF8String:c.label];
      label.textAlignment = NSTextAlignmentCenter;
      label.font = [UIFont systemFontOfSize:(c.kind == kButton ? 16 : 15)
                                     weight:UIFontWeightBold];
      label.adjustsFontSizeToFitWidth = YES;
      label.minimumScaleFactor = .5;
      label.textColor = [UIColor colorWithWhite:1 alpha:.9];
      label.backgroundColor = [UIColor colorWithWhite:0 alpha:.22];
      label.layer.borderColor = Tint(c.tint, .6).CGColor;
      label.layer.borderWidth = 2;
      label.layer.masksToBounds = YES;
      label.userInteractionEnabled = NO;
      [_labels addObject:label];
      [self addSubview:label];
    }
    _mute = [UILabel new];
    _mute.textAlignment = NSTextAlignmentCenter;
    _mute.font = [UIFont systemFontOfSize:18];
    _mute.backgroundColor = [UIColor colorWithWhite:0 alpha:.22];
    _mute.layer.borderColor = [UIColor colorWithWhite:1 alpha:.6].CGColor;
    _mute.layer.borderWidth = 2;
    _mute.layer.masksToBounds = YES;
    _mute.userInteractionEnabled = NO;
    _mute.text = fh2_audio_is_muted() ? @"🔇" : @"🔊";
    [self addSubview:_mute];
    _fill = OverlayButton(@"FILL", @"Stretch to fill");
    [_fill addTarget:self action:@selector(toggleFill) forControlEvents:UIControlEventTouchUpInside];
    UpdateOverlayButton(_fill, Fh2StretchToFillEnabled());
    _fill.hidden = YES;
    [self addSubview:_fill];
    _touchToggle = OverlayButton(@"TOUCH", @"Touch controls");
    [_touchToggle addTarget:self action:@selector(toggleTouchControls)
           forControlEvents:UIControlEventTouchUpInside];
    _touchToggle.hidden = YES;
    [self addSubview:_touchToggle];
    if (g_stick && Fh2HapticAvailable()) {
      _rumble = OverlayButton(@"RUMBLE", @"Phone game vibration");
      [_rumble addTarget:self action:@selector(toggleRumble)
           forControlEvents:UIControlEventTouchUpInside];
      UpdateOverlayButton(_rumble, Fh2HapticEnabled());
      _rumble.hidden = YES;
      [self addSubview:_rumble];
    }
    _revealButtonsGesture = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                  action:@selector(showOverlayButtons)];
    _revealButtonsGesture.delegate = self;
    _revealButtonsGesture.cancelsTouchesInView = NO;
    _revealButtonsGesture.delaysTouchesEnded = NO;
    _stickBase = [UIView new];
    _stickBase.userInteractionEnabled = NO;
    _stickBase.backgroundColor = [UIColor colorWithWhite:0 alpha:.18];
    _stickBase.layer.borderColor = [UIColor colorWithWhite:1 alpha:.45].CGColor;
    _stickBase.layer.borderWidth = 2;
    [self addSubview:_stickBase];
    _stickKnob = [UIView new];
    _stickKnob.userInteractionEnabled = NO;
    _stickKnob.backgroundColor = [UIColor colorWithWhite:1 alpha:.35];
    [self addSubview:_stickKnob];
    _haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [_haptic prepare];
    _stats = [UILabel new];
    _stats.userInteractionEnabled = NO;
    _stats.backgroundColor = [UIColor colorWithWhite:0.045 alpha:0.60];
    _stats.textColor = [UIColor colorWithWhite:0.98 alpha:0.96];
    _stats.textAlignment = NSTextAlignmentCenter;
    _stats.numberOfLines = 5;
    _stats.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightMedium];
    _stats.layer.cornerRadius = 9;
    _stats.clipsToBounds = YES;
    _stats.text = @"FPS —\nCPU —\nGPU —\nRAM —\nHEAT —";
    [self addSubview:_stats];
#if FH2_DUO_OPTIONS
    [self installOptions];
#endif

    _touchControlsVisible = YES;
    NSNotificationCenter* notifications = NSNotificationCenter.defaultCenter;
    [notifications addObserver:self selector:@selector(updateConnectedControllers:)
                          name:GCControllerDidConnectNotification object:nil];
    [notifications addObserver:self selector:@selector(updateConnectedControllers:)
                          name:GCControllerDidDisconnectNotification object:nil];
    [notifications addObserver:self selector:@selector(cancelInputs:)
                          name:UIApplicationWillResignActiveNotification object:nil];
    [self updateConnectedControllers:nil];

    __weak Fh2TouchControls* weakSelf = self;
    _lastTick = CACurrentMediaTime();
    _timer = [NSTimer timerWithTimeInterval:1.0 / 60.0
                                    repeats:YES
                                      block:^(NSTimer*) { [weakSelf tick]; }];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
  }
  return self;
}

#if FH2_DUO_OPTIONS
#include "duo_menu.inc"
#endif

- (void)dealloc {
  [NSNotificationCenter.defaultCenter removeObserver:self];
  [_timer invalidate];
  [_hideButtonsTimer invalidate];
}

- (void)didMoveToWindow {
  [super didMoveToWindow];
  if (_revealButtonsGesture.view != self.window) {
    [_revealButtonsGesture.view removeGestureRecognizer:_revealButtonsGesture];
    [self.window addGestureRecognizer:_revealButtonsGesture];
  }
}

- (CGRect)area {
  return UIEdgeInsetsInsetRect(self.bounds, self.safeAreaInsets);
}

- (CGFloat)stickRadius {
  return MAX(40, kStickRadius * self.area.size.height);
}

- (void)layoutSubviews {
  [super layoutSubviews];
  [self releaseAllTouches];
  CGRect a = self.area;
  for (NSInteger i = 0; i < kControlCount; ++i) {
    const PadControl& c = kControls[i];
    CGFloat w = MAX(40, c.w * a.size.width), h = MAX(40, c.h * a.size.height);
    if (c.kind == kButton && c.button >= 0x1000) w = h = MIN(w, h);  // round face buttons
    _labels[i].frame = CGRectMake(a.origin.x + c.x * a.size.width,
                                  a.origin.y + c.y * a.size.height, w, h);
    _labels[i].layer.cornerRadius =
        (c.kind == kButton && c.button >= 0x1000) ? w / 2 : MIN(w, h) / 4;
  }
  {
    // Mute button: top row, between L3 and BACK.
    CGFloat side = MAX(40, MIN(.060 * a.size.width, .095 * a.size.height));
    _mute.frame = CGRectMake(a.origin.x + .27 * a.size.width, a.origin.y + .035 * a.size.height,
                             side, side);
    _mute.layer.cornerRadius = side / 4;
  }
  CGFloat buttonWidth = MAX(76, .085 * a.size.width);
  CGFloat buttonY = a.origin.y + MAX(54, .155 * a.size.height);
  CGFloat gap = 8;
  // Rumble is phone-only. A connected controller uses the same slot for TOUCH.
  const unsigned slots = 1 + (_options != nil) + (_controllerConnected || _rumble);
  CGFloat fillX = CGRectGetMidX(a) - (slots * (buttonWidth + gap) - gap) / 2;
  _fill.frame = CGRectMake(fillX, buttonY, buttonWidth, 44);
  _options.frame = CGRectOffset(_fill.frame, buttonWidth + gap, 0);
  _touchToggle.frame = CGRectOffset(_fill.frame, (_options ? 2 : 1) * (buttonWidth + gap), 0);
  _rumble.frame = _touchToggle.frame;
  CGFloat r = self.stickRadius;
  _stickRest = CGPointMake(a.origin.x + .045 * a.size.width + r,
                           a.origin.y + a.size.height - .06 * a.size.height - r);
  _stickBase.bounds = CGRectMake(0, 0, 2 * r, 2 * r);
  _stickBase.layer.cornerRadius = r;
  CGFloat k = r * .8;
  _stickKnob.bounds = CGRectMake(0, 0, k, k);
  _stickKnob.layer.cornerRadius = k / 2;
  [self placeStickAt:_stickRest knob:_stickRest];
  _stats.frame = CGRectMake(a.origin.x + 8, a.origin.y + 8, 114, 88);
}

- (void)updateConnectedControllers:(__unused NSNotification*)notification {
  BOOL connected = GCController.controllers.count != 0;
  if (connected == _controllerConnected) {
    return;
  }

  _controllerConnected = connected;
  _touchToggle.hidden = !connected || _fill.hidden;
  _rumble.hidden = connected || _fill.hidden;
  [self setTouchControlsVisible:!connected];
  [self setNeedsLayout];
}

- (void)setTouchControlsVisible:(BOOL)visible {
  _touchControlsVisible = visible;
  [self releaseAllTouches];
  for (UILabel* label in _labels) {
    label.hidden = !visible;
  }
  _mute.hidden = !visible;
  _stickBase.hidden = !visible;
  _stickKnob.hidden = !visible;
  UpdateOverlayButton(_touchToggle, visible);
}

- (void)toggleTouchControls {
  [self setTouchControlsVisible:!_touchControlsVisible];
  [self showOverlayButtons];
  [_haptic impactOccurred];
}

- (void)toggleRumble {
  Fh2HapticSetEnabled(!Fh2HapticEnabled());
  UpdateOverlayButton(_rumble, Fh2HapticEnabled());
  [self showOverlayButtons];
}

- (void)showOverlayButtons {
  if (_settings) return;
  _options.hidden = NO;
  _fill.hidden = NO;
  _touchToggle.hidden = !_controllerConnected;
  _rumble.hidden = _controllerConnected;
  [_hideButtonsTimer invalidate];
  __weak Fh2TouchControls* weakSelf = self;
  _hideButtonsTimer = [NSTimer timerWithTimeInterval:4.0 repeats:NO block:^(NSTimer*) {
    [weakSelf hideOverlayButtons];
  }];
  [NSRunLoop.mainRunLoop addTimer:_hideButtonsTimer forMode:NSRunLoopCommonModes];
}

- (void)hideOverlayButtons {
  _options.hidden = YES;
  _fill.hidden = YES;
  _touchToggle.hidden = YES;
  _rumble.hidden = YES;
  _hideButtonsTimer = nil;
}

- (BOOL)gestureRecognizer:(__unused UIGestureRecognizer*)gestureRecognizer
       shouldReceiveTouch:(UITouch*)touch {
  if (_settings || (_options && [touch.view isDescendantOfView:_options])) return NO;
  if ([touch.view isDescendantOfView:_fill] || [touch.view isDescendantOfView:_touchToggle] ||
      (_rumble && [touch.view isDescendantOfView:_rumble])) {
    return NO;
  }
  if (!_touchControlsVisible) {
    return YES;
  }

  CGPoint point = [touch locationInView:self];
  if (CGRectContainsPoint(CGRectInset(_mute.frame, -6, -6), point) ||
      [self inSteerZone:point] || [self gasZone:point reach:60]) {
    return NO;
  }
  for (UILabel* label in _labels) {
    if (CGRectContainsPoint(CGRectInset(label.frame, -6, -6), point)) {
      return NO;
    }
  }
  return YES;
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent*)event {
  if (_settings) return [super pointInside:point withEvent:event];
  if (_options && !_options.hidden && CGRectContainsPoint(_options.frame, point)) return YES;
  if (_touchControlsVisible) {
    return [super pointInside:point withEvent:event];
  }
  return (!_fill.hidden && CGRectContainsPoint(_fill.frame, point)) ||
         (!_touchToggle.hidden && CGRectContainsPoint(_touchToggle.frame, point)) ||
         (_rumble && !_rumble.hidden && CGRectContainsPoint(_rumble.frame, point));
}

- (void)toggleFill {
  BOOL enabled = !Fh2StretchToFillEnabled();
  [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kStretchToFillPreference];
  Fh2ApplyStretchToFill(enabled);
  UpdateOverlayButton(_fill, enabled);
  [self showOverlayButtons];
  [_haptic impactOccurred];
}

- (void)updatePerformance {
  CFTimeInterval now = CACurrentMediaTime();
  CFTimeInterval elapsed = now - _performanceShownAt;
  if (elapsed < 0.5) {
    return;
  }
  _performanceShownAt = now;

  const float fps = rex_fps_guest.load(std::memory_order_relaxed);
  NSString* frames = fps >= 0 ? [NSString stringWithFormat:@"%5.1f", fps] : @"—";

  auto memory = ProcessMemoryGiB();
  NSString* ram = memory ? [NSString stringWithFormat:@"%.2f GB", *memory] : @"—";

  auto cpu = ProcessCPUSeconds();
  std::optional<double> cpuPercent;
  if (cpu && _previousCPUSeconds && *cpu >= *_previousCPUSeconds) {
    double cores = MAX(1, NSProcessInfo.processInfo.activeProcessorCount);
    cpuPercent = 100.0 * (*cpu - *_previousCPUSeconds) / (elapsed * cores);
  }
  _previousCPUSeconds = cpu;

  _stats.text = [NSString stringWithFormat:@"FPS %@\nCPU %@\nGPU %@\nRAM %@\nHEAT %@", frames,
                  Percentage(cpuPercent), Percentage(GpuBusyPercent(now)), ram,
                  ThermalLabel(NSProcessInfo.processInfo.thermalState)];
}

- (void)placeStickAt:(CGPoint)center knob:(CGPoint)knob {
  _stickBase.center = center;
  _stickKnob.center = knob;
}

- (BOOL)gasZone:(CGPoint)p reach:(CGFloat)reach {
  const CGRect frame = _labels[kGasIndex].frame;
  // The right and bottom margins are usable pedal space, including the
  // corner beyond the safe area. Never extend past the actual view.
  if (!CGRectContainsPoint(self.bounds, p) || CGRectIsEmpty(frame)) return NO;
  const CGFloat dx = MAX(0., CGRectGetMinX(frame) - p.x);
  const CGFloat dy = MAX(0., CGRectGetMinY(frame) - p.y);
  return dx * dx + dy * dy <= reach * reach;
}

- (BOOL)inSteerZone:(CGPoint)p {
  CGRect a = self.area;
  CGFloat nx = (p.x - a.origin.x) / a.size.width, ny = (p.y - a.origin.y) / a.size.height;
  return nx < kSteerMaxX && ny > kSteerMinY;
}

- (BOOL)isCaptured:(NSInteger)capture {
  for (NSNumber* n in _captures.objectEnumerator) {
    if (n.integerValue == capture) return YES;
  }
  return NO;
}

- (void)cancelInputs:(__unused NSNotification*)notification {
#if FH2_DUO_OPTIONS
  if (_requestedRate > 30) [self chooseTarget:30];
#endif
  Fh2HapticStop();
  [self releaseAllTouches];
}

- (void)releaseAllTouches {
  [_captures removeAllObjects];
  _lookDelta = CGPointZero;
  _lookX = _lookY = 0;
  _lastButtons = 0;
  fh2_touch_pad zero = {0};
  fh2_touch_store(zero);
  [self placeStickAt:_stickRest knob:_stickRest];
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  if (!_touchControlsVisible) {
    return;
  }
  for (UITouch* touch in touches) {
    CGPoint p = [touch locationInView:self];
    if (CGRectContainsPoint(CGRectInset(_mute.frame, -6, -6), p)) {
      _mute.text = fh2_audio_toggle_mute() ? @"🔇" : @"🔊";
      [_haptic impactOccurred];
      continue;
    }
    NSInteger capture = kCaptureLook;
    // Prefer the printed control under a finger over a neighbor's expanded hit area.
    for (CGFloat inset : {0., -6.}) {
      for (NSInteger i = kControlCount - 1; i >= 0; --i) {
        if (CGRectContainsPoint(CGRectInset(_labels[i].frame, inset, inset), p)) {
          capture = i;
          break;
        }
      }
      if (capture >= 0) break;
    }
    if (capture == kCaptureLook && [self gasZone:p reach:60]) {
      capture = [self gasZone:p reach:GasReach(touch, NO)] ? kGasIndex : kApproachGas;
    }
    if (capture == kCaptureLook && [self inSteerZone:p]) capture = kCaptureStick;
    // One steering thumb and one look thumb at a time; buttons are independent.
    if (capture < 0 && [self isCaptured:capture]) continue;
    if (capture == kCaptureStick) {
      _stickCenter = p;
      [self placeStickAt:p knob:p];
    }
    [_captures setObject:@(capture) forKey:touch];
  }
  [self publish];
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  for (UITouch* touch in touches) {
    NSNumber* capture = [_captures objectForKey:touch];
    if (capture && capture.integerValue == kApproachGas) {
      CGPoint p = [touch locationInView:self];
      if ([self gasZone:p reach:GasReach(touch, NO)]) {
        BOOL blocked = NO;
        for (NSInteger i = 1; i < kControlCount; ++i) {
          if (CGRectContainsPoint(_labels[i].frame, p)) { blocked = YES; break; }
        }
        if (!blocked) [_captures setObject:@(kGasIndex) forKey:touch];
      } else if (![self gasZone:p reach:70]) {
        // Resume the camera on the next move without replaying the approach.
        if ([self isCaptured:kCaptureLook]) [_captures removeObjectForKey:touch];
        else [_captures setObject:@(kCaptureLook) forKey:touch];
      }
    } else if (capture && capture.integerValue == kCaptureLook) {
      CGPoint p = [touch locationInView:self], prev = [touch previousLocationInView:self];
      _lookDelta.x += p.x - prev.x;
      _lookDelta.y += p.y - prev.y;
    }
  }
  [self publish];
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  for (UITouch* touch in touches) {
    NSInteger capture = [[_captures objectForKey:touch] integerValue];
    if (capture == kCaptureLook) {
      _lookDelta = CGPointZero;
      _lookX = _lookY = 0;
    } else if (capture == kCaptureStick) {
      [self placeStickAt:_stickRest knob:_stickRest];
    }
    [_captures removeObjectForKey:touch];
  }
  [self publish];
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  [self touchesEnded:touches withEvent:event];
}

- (fh2_touch_pad)currentState {
  fh2_touch_pad s = {0};
  for (NSInteger i = 0; i < kControlCount; ++i) {
    _labels[i].backgroundColor = [UIColor colorWithWhite:0 alpha:.22];
  }
  for (UITouch* touch in _captures) {
    NSInteger i = [[_captures objectForKey:touch] integerValue];
    CGPoint p = [touch locationInView:self];
    if (i == kCaptureStick) {
      CGFloat r = self.stickRadius;
      CGFloat x = (p.x - _stickCenter.x) / r, y = (_stickCenter.y - p.y) / r;
      CGFloat mag = hypot(x, y);
      // Small dead zone, full lock just inside the ring.
      CGFloat strength = MIN(1, MAX(0, (mag - .08) / .82));
      if (mag > 0) {
        x = x / mag * strength;
        y = y / mag * strength;
      }
      s.lx = (int16_t)lround(x * 32767);
      s.ly = (int16_t)lround(y * 32767);
      CGFloat shown = MIN(mag, 1.0) * r;
      CGFloat ang = atan2(_stickCenter.y - p.y, p.x - _stickCenter.x);
      _stickKnob.center =
          CGPointMake(_stickCenter.x + cos(ang) * shown, _stickCenter.y - sin(ang) * shown);
    } else if (i >= 0 && (i == kGasIndex
               ? [self gasZone:p reach:GasReach(touch, YES)]
               : CGRectContainsPoint(CGRectInset(_labels[i].frame, -14, -14), p))) {
      const PadControl& c = kControls[i];
      s.buttons |= c.button;
      if (c.kind == kPedalGas) s.right_trigger = 255;
      if (c.kind == kPedalBrake) s.left_trigger = 255;
      _labels[i].backgroundColor = Tint(c.tint, .45);
    }
  }
  return s;
}

- (void)publish {
  fh2_touch_pad s = [self currentState];
  s.rx = _lookX;
  s.ry = _lookY;
  uint16_t pressed = (uint16_t)(s.buttons & ~_lastButtons);
  if (pressed) [_haptic impactOccurred];
  _lastButtons = s.buttons;
  fh2_touch_store(s);
}

- (void)tick {
  // Keep the overlay above SDL's view if UIKit reorders the window.
  if (self.superview && self.superview.subviews.lastObject != self) {
    [self.superview bringSubviewToFront:self];
  }
  if (!_stats.hidden) [self updatePerformance];
  if (_settings) return;
  if (!_touchControlsVisible) {
    return;
  }
  fh2_touch_pad s = [self currentState];
  CFTimeInterval now = CACurrentMediaTime();
  double elapsed = MAX(1.0 / 240.0, now - _lastTick);
  _lastTick = now;
  // Normalise swipe distance to a 60 Hz sample.
  double scale = 1.0 / (16.0 * elapsed * 60.0);
  s.rx = (int16_t)lround(MAX(-1.0, MIN(1.0, _lookDelta.x * scale)) * 32767);
  s.ry = (int16_t)lround(MAX(-1.0, MIN(1.0, -_lookDelta.y * scale)) * 32767);
  _lookX = s.rx;
  _lookY = s.ry;
  _lookDelta = CGPointZero;
  _lastButtons = s.buttons;
  fh2_touch_store(s);
}
@end

// ---- install ----------------------------------------------------------------
static Fh2TouchControls* g_overlay;

static UIWindow* Fh2FindWindow(void) {
  for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class]) continue;
    UIWindowScene* ws = (UIWindowScene*)scene;
    for (UIWindow* w in ws.windows) {
      if (w.isKeyWindow) return w;
    }
    if (ws.windows.count) return ws.windows.firstObject;
  }
  return nil;
}

static void Fh2TryInstall(void) {
  if (g_overlay) return;
  UIWindow* window = Fh2FindWindow();
  if (!window || !window.rootViewController) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ Fh2TryInstall(); });
    return;
  }
  Fh2ConnectGamepad();
  Fh2ApplyStretchToFill(Fh2StretchToFillEnabled());
  Fh2ApplyMute(fh2_audio_is_muted());
  g_overlay = [[Fh2TouchControls alloc] initWithFrame:window.bounds];
  [window addSubview:g_overlay];
  [window bringSubviewToFront:g_overlay];
  NSLog(@"[fh2 touch] overlay installed on %@", window);
}

extern "C" void fh2_touch_install(void) {
  dispatch_async(dispatch_get_main_queue(), ^{ Fh2TryInstall(); });
}
