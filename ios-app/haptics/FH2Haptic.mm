// SPDX-License-Identifier: GPL-3.0-only
// Added layered phone vibration, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

// Vibration for SDL's touch gamepad only. No controller profile or motor
// state is changed on the Xbox side, and no engine is created until a request.
#include "FH2Haptic.h"
#include "Motors.h"
#import <CoreHaptics/CoreHaptics.h>
#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#import <UIKit/UIKit.h>
#include <os/lock.h>
#include <time.h>

#ifndef FH2_RUMBLE_NOLOG
#include <rex/logging/log_category.h>
#define FH2_RUMBLE_LOG(...) REXLOG_INFO(__VA_ARGS__)
#else
#define FH2_RUMBLE_LOG(...) ((void)0)
#endif

namespace {
using namespace fh2rumble;
NSString *const pref=@"FH2PhoneRumble";
uint64_t clockNs(){ return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

// SDL callbacks can hold its joystick lock. Only exchange the most recent
// motor values under this lock. Never run Core Haptics or UIKit from SDL.
os_unfair_lock lock=OS_UNFAIR_LOCK_INIT;
Mailbox mailbox;
dispatch_queue_t output;
template<typename F> auto withBox(F f){
    os_unfair_lock_lock(&lock);
    auto v=f(mailbox);
    os_unfair_lock_unlock(&lock);
    return v;
}

// Owned solely by the serial output queue, including interruption recovery.
CHHapticEngine *engine;
id<CHHapticAdvancedPatternPlayer> player;
// One engine and a small lazy cache of fixed, non-looping transients.
// Only allocate each strength once, including its reduced equivalent.
id<CHHapticPatternPlayer> accents[2][3], lastAccent;
Limiter limiter;
uint64_t accentRetry;
struct Readings {
    unsigned samples{},peakLow{},peakHigh{},hits{};
    uint64_t next{};
    void update(const Message& msg,bool hit,uint64_t now) {
        ++samples;
        peakLow=std::max(peakLow,msg.pair&65535u);
        peakHigh=std::max(peakHigh,unsigned(msg.pair>>16));
        hits+=hit;
        if(!next)next=now+10000000000ull;
        if(now<next)return;
        FH2_RUMBLE_LOG("FH2 layered rumble updates={} lowPeak={} highPeak={} transients={} reduced={}",
                       samples,peakLow,peakHigh,hits,msg.mode==Reduced);
        *this={};
    }
} readings;

void forgetAccents(){
    lastAccent=nil;
    for(auto& bank:accents)for(auto& p:bank)p=nil;
}

bool accent(const Message& msg) {
    const auto t=clockNs();
    if(t<accentRetry || !limiter.accept(msg.hit,msg.mode,t))return false;
    const unsigned level=msg.hit.level-1;
    const bool reduced=msg.mode==Reduced;
    id<CHHapticPatternPlayer> pulse=accents[reduced][level];
    NSError *err=nil;
    if(!pulse){
        constexpr float force[]={.14f,.25f,.40f};
        constexpr float sharp[]={.62f,.73f,.86f};
        auto event=[[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticTransient
           parameters:@[
             [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticIntensity
                value:force[level]*(reduced?.70f:1.f)],
             [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticSharpness
                value:sharp[level]]]
           relativeTime:0];
        auto pattern=[[CHHapticPattern alloc] initWithEvents:@[event] parameters:@[] error:&err];
        if(pattern)pulse=[engine createPlayerWithPattern:pattern error:&err];
        accents[reduced][level]=pulse;
    }
    // A delayed factory call may have crossed an interruption, a zero
    // request, or a mode switch. Never replay old activity on resume.
    if(!msg.hit.fresh(clockNs()) || !withBox([&](Mailbox& b){
        return b.attached && b.msg.mode==msg.mode && b.msg.pair!=0;
    }))return false;
    if(!pulse || ![pulse startAtTime:CHHapticTimeImmediate error:&err]){
        // Losing the optional accent must never tear down a steady motor.
        accents[reduced][level]=nil;
        accentRetry=clockNs()+2000000000ull;
        FH2_RUMBLE_LOG("FH2 layered rumble transient unavailable error={}",long(err.code));
        return false;
    }
    lastAccent=pulse;
    return true;
}
uint64_t retryAfter, nextChange;
bool watchdog, first=true;
void silence(bool shutdown){
    [lastAccent cancelAndReturnError:nil];
    lastAccent=nil;
    [player cancelAndReturnError:nil];
    player=nil;
    nextChange=0;
    if(shutdown){
        forgetAccents();
        [engine stopWithCompletionHandler:nil];
        engine=nil;
    }
}
void failed(NSError *err){
    FH2_RUMBLE_LOG("FH2 phone rumble unavailable error={}",long(err.code));
    silence(true);
    retryAfter=clockNs()+2000000000ull;
}
bool startEngine(){
    if(engine)return true;
    if(clockNs()<retryAfter)return false;
    NSError *err=nil;
    engine=[[CHHapticEngine alloc] initAndReturnError:&err];
    if(!engine){failed(err);return false;}
    engine.playsHapticsOnly=YES;
    engine.autoShutdownEnabled=YES;
    __weak CHHapticEngine *current=engine;
    void (^invalidate)(void)=^{
        dispatch_async(output,^{
            if(engine && engine==current){
                forgetAccents();
                player=nil;
                nextChange=0;
                engine=nil;
            }
        });
    };
    engine.stoppedHandler=^(CHHapticEngineStoppedReason reason){invalidate();};
    engine.resetHandler=invalidate;
    if(![engine startAndReturnError:&err]){failed(err);return false;}
    return true;
}

// One timer for a sustained effect, independent of the guest update rate.
// Stop the actuator if the title, SDL or the emulator ceases to send updates.
void arm(uint64_t now,uint64_t until){
    if(watchdog)return;
    watchdog=true;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,int64_t(until>now?until-now:0)),output,^{
        watchdog=false;
        if(!player)return;
        const uint64_t t=clockNs();
        const auto end=withBox([&](Mailbox& b){
            if(t>=b.msg.until){ b.msg.pair=0; b.msg.hit={}; }
            return b.msg.pair ? b.msg.until : 0;
        });
        if(end)arm(t,end);
        else silence(false);
    });
}

void drain(){
    const uint64_t now=clockNs();
    Message msg=withBox([&](Mailbox& b){
        // Consume a stop atomically. An immediately following request must
        // queue its own drain, even when it arrives while shutting down.
        return b.msg.pair ? b.msg : b.take(now);
    });
    if(!msg.pair){silence(msg.mode==Silent);return;}
    // Coalesce rapid parameter changes to 50 Hz. A stop skips rate limiting.
    if(now<nextChange){
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,int64_t(nextChange-now)),output,^{ drain(); });
        return;
    }
    if(!startEngine()){
        withBox([](Mailbox& b){b.queued=false;return 0;});
        return;
    }
    // Startup can take a moment. Check again before starting any effect.
    msg=withBox([](Mailbox& b){return b.take(clockNs());});
    const auto feel=mix(msg.pair,msg.mode);
    if(!msg.pair || feel.intensity<=0){silence(msg.mode==Silent);return;}

    NSError *err=nil;
    NSArray *params=@[
        [[CHHapticDynamicParameter alloc] initWithParameterID:CHHapticDynamicParameterIDHapticIntensityControl
           value:feel.intensity relativeTime:0],
        [[CHHapticDynamicParameter alloc] initWithParameterID:CHHapticDynamicParameterIDHapticSharpnessControl
           value:feel.sharpness relativeTime:0]
    ];
    const bool begin=!player;
    if(begin){
        CHHapticEvent *event=[[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous
           parameters:@[
             [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticIntensity value:.80f],
             [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticSharpness value:.50f]]
           relativeTime:0 duration:3.];
        CHHapticPattern *pattern=[[CHHapticPattern alloc] initWithEvents:@[event] parameters:@[] error:&err];
        if(pattern)player=[engine createAdvancedPlayerWithPattern:pattern error:&err];
        if(!player){failed(err);return;}
        player.loopEnabled=YES;
        player.loopEnd=3.;
    }
    // Keep motor values out of the looping pattern. Replaying its first
    // sample every 3 seconds would override more recent guest requests.
    if(![player sendParameters:params atTime:CHHapticTimeImmediate error:&err]){
        failed(err);return;
    }
    if(begin){
        if(![player startAtTime:CHHapticTimeImmediate error:&err]){failed(err);return;}
        if(first){
            first=false;
            FH2_RUMBLE_LOG("FH2 phone rumble started SDL low={} high={} reduced={}",
                            msg.pair&65535u,msg.pair>>16,msg.mode==Reduced);
        }
    }
    const bool hit=msg.hit.level && accent(msg);
    readings.update(msg,hit,clockNs());
    nextChange=clockNs()+20000000ull;
    arm(clockNs(),msg.until);
}

void schedule(bool submit){
    if(submit)dispatch_async(output,^{@autoreleasepool { drain(); }});
}

void adjust(){
    NSProcessInfo *p=NSProcessInfo.processInfo;
    const auto mode=route(Fh2HapticAvailable(),Fh2HapticEnabled(),
        UIApplication.sharedApplication.applicationState==UIApplicationStateActive,
        GCController.controllers.count!=0,int(p.thermalState),p.lowPowerModeEnabled);
    schedule(withBox([&](Mailbox& b){return b.select(mode);}));
}
}

extern "C" bool Fh2HapticEnabled(){
    NSUserDefaults *d=NSUserDefaults.standardUserDefaults;
    return ![d objectForKey:pref] || [d boolForKey:pref];
}
extern "C" bool Fh2HapticAvailable(){
    static bool supported=CHHapticEngine.capabilitiesForHardware.supportsHaptics;
    return supported;
}
extern "C" void Fh2HapticSetEnabled(bool enabled){
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:pref];
    if(output)adjust();
}
extern "C" void Fh2HapticPrepare(){
    // Called on main before SDL_AttachVirtualJoystick. The virtual gamepad
    // lives for the lifetime of this app.
    static dispatch_once_t once;
    dispatch_once(&once,^{
        output=dispatch_queue_create("fh2.pad.phone",DISPATCH_QUEUE_SERIAL);
        NSNotificationCenter *center=NSNotificationCenter.defaultCenter;
        for(NSString *name in @[UIApplicationWillResignActiveNotification,UIApplicationDidEnterBackgroundNotification,
                                 UIApplicationWillTerminateNotification,GCControllerDidConnectNotification]){
            [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification*){
                schedule(withBox([](Mailbox& b){return b.select(Silent);}));
            }];
        }
        for(NSString *name in @[UIApplicationDidBecomeActiveNotification,GCControllerDidDisconnectNotification,
                                 NSProcessInfoThermalStateDidChangeNotification,NSProcessInfoPowerStateDidChangeNotification]){
            [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification*){
                adjust();
            }];
        }
        FH2_RUMBLE_LOG("FH2 phone rumble supported={} enabled={} FH2 layered rumble",Fh2HapticAvailable(),Fh2HapticEnabled());
    });
    withBox([](Mailbox& b){b.attached=true;b.last=0;return 0;});
    adjust();
}
extern "C" void Fh2HapticStop(){
    if(output)schedule(withBox([](Mailbox& b){return b.stop();}));
}
extern "C" bool SDLCALL Fh2HapticRumble(void *, Uint16 low, Uint16 high){
    const uint32_t pair=low|(uint32_t(high)<<16);
    schedule(withBox([&](Mailbox& b){return b.request(pair,clockNs());}));
    return true;
}
extern "C" void SDLCALL Fh2HapticCleanup(void *){
    schedule(withBox([](Mailbox& b){b.attached=false;return b.select(Silent);}));
}
