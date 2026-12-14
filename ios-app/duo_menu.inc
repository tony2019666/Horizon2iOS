// SPDX-License-Identifier: GPL-3.0-only
// Added 2026-12-13. See third-party/FH2-Recompiled-LICENSE.
// Included inside the touch view implementation. All UI work runs on the main thread.
- (BOOL)rateLimited {
  return NSProcessInfo.processInfo.thermalState >= NSProcessInfoThermalStateSerious ||
         UIApplication.sharedApplication.applicationState != UIApplicationStateActive;
}

- (void)chooseTarget:(unsigned)rate {
  if (const auto set = MetalFunction<void (*)(unsigned)>("Fh2SetFrameTarget")) {
    _requestedRate = (rate == 40 || rate == 60) && ![self rateLimited] ? rate : 30;
    set(_requestedRate);
  }
}

- (void)resetTarget:(__unused NSNotification*)note {
  if (_requestedRate > 30 && [self rateLimited]) [self chooseTarget:30];
}

- (void)closeSettings {
  [_settings removeFromSuperview];
  _settings = nil;
  _lastTick = CACurrentMediaTime();
  UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, nil);
}

- (void)openSettings {
  if (_settings) return;
  [self hideOverlayButtons];
  [self releaseAllTouches];
  __weak Fh2TouchControls* weak = self;
  _settings = CreateGameSettingsPanel(!_stats.hidden, ^(BOOL show) {
    Fh2TouchControls* owner = weak;
    if (!owner) return;
    owner->_stats.hidden = !show;
    [NSUserDefaults.standardUserDefaults setBool:!show forKey:duo::kHideHUD];
  }, ^{ [weak closeSettings]; });
  _settings.frame = self.bounds;
  _settings.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  [self addSubview:_settings];
  UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, _settings);
}

- (NSArray<UIMenuElement*>*)drivingOptions {
  __weak Fh2TouchControls* weak = self;
  NSMutableArray<UIMenuElement*>* rows = [NSMutableArray new];
  if (MetalFunction<bool (*)(bool)>("RexMetalSetFillDisplay")) {
    UIAction* scale = [UIAction actionWithTitle:@"MetalFX upscaling"
        image:[UIImage systemImageNamed:@"arrow.up.left.and.arrow.down.right"] identifier:nil
        handler:^(__unused UIAction* action) {
          [NSUserDefaults.standardUserDefaults setBool:!duo::scalingEnabled() forKey:duo::kScale];
        }];
    scale.state = duo::scalingEnabled() ? UIMenuElementStateOn : UIMenuElementStateOff;
    scale.subtitle = @"Screen resolution where supported · Restart app to apply";
    [rows addObject:scale];
  }
  if (MetalFunction<void (*)(unsigned)>("Fh2SetFrameTarget")) {
    NSMutableArray<UIAction*>* targets = [NSMutableArray new];
    for (unsigned rate : {30u, 40u, 60u}) {
      UIAction* item = [UIAction actionWithTitle:[NSString stringWithFormat:@"%u fps", rate]
          image:nil identifier:nil handler:^(__unused UIAction* action) { [weak chooseTarget:rate]; }];
      item.state = (_requestedRate == rate) ? UIMenuElementStateOn : UIMenuElementStateOff;
      if (rate > 30 && [self rateLimited]) {
        item.attributes = UIMenuElementAttributesDisabled;
        item.subtitle = @"Available when cool and active";
      } else {
        item.subtitle = rate == 30 ? @"Original target" : @"Experimental · This session";
      }
      [targets addObject:item];
    }
    UIMenu* rates = [UIMenu menuWithTitle:@"Frame rate" children:targets];
    rates.subtitle = [NSString stringWithFormat:@"Target %u fps", _requestedRate];
    [rows addObject:rates];
  }
  UIAction* settings = [UIAction actionWithTitle:@"Settings"
      image:[UIImage systemImageNamed:@"gearshape"] identifier:nil
      handler:^(__unused UIAction* action) { [weak openSettings]; }];
  settings.subtitle = @"Background shader compilation and performance HUD";
  [rows addObject:settings];
  return rows;
}

- (void)installOptions {
  _requestedRate = 30;
  _options = OverlayButton(@"OPTIONS", @"Driving options");
  UpdateOverlayButton(_options, NO);
  _options.hidden = YES;
  _options.showsMenuAsPrimaryAction = YES;
  __weak Fh2TouchControls* weak = self;
  UIDeferredMenuElement* items = [UIDeferredMenuElement elementWithUncachedProvider:
      ^(void (^complete)(NSArray<UIMenuElement*>*)) {
        [weak releaseAllTouches];
        complete([weak drivingOptions] ?: @[]);
      }];
  _options.menu = [UIMenu menuWithTitle:@"Driving options" children:@[items]];
  [self addSubview:_options];
  _stats.hidden = [NSUserDefaults.standardUserDefaults boolForKey:duo::kHideHUD];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(resetTarget:)
      name:NSProcessInfoThermalStateDidChangeNotification object:nil];
}
