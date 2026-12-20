// The built driver, loaded as the audio service would load it, with this
// file in the audio service's place: it hands over a list of devices, reads
// what appears, opens devices as an app would and passes sound through.
#import <CoreAudio/AudioHardware.h>
#import <CoreAudio/AudioServerPlugIn.h>
#import <XCTest/XCTest.h>

#include <dlfcn.h>
#include <map>
#include <mutex>
#include <string>
#include <vector>

static const AudioObjectPropertySelector kVersion = 'wlvr', kList = 'wlls', kStatus = 'wlst';

/// The audio service's side of the interface.
struct FakeHost {
    AudioServerPlugInHostInterface interface;
    std::mutex mutex;
    NSMutableDictionary *storage;
    std::vector<std::pair<AudioObjectID, AudioObjectPropertySelector>> changes;

    static FakeHost *From(AudioServerPlugInHostRef ref) { return (FakeHost *)ref; }

    FakeHost() : storage([NSMutableDictionary dictionary]) {
        interface.PropertiesChanged = [](AudioServerPlugInHostRef ref, AudioObjectID object, UInt32 count,
                                         const AudioObjectPropertyAddress *addresses) -> OSStatus {
            std::lock_guard<std::mutex> lock(From(ref)->mutex);
            for (UInt32 i = 0; i < count; i++) From(ref)->changes.push_back({object, addresses[i].mSelector});
            return 0;
        };
        interface.CopyFromStorage = [](AudioServerPlugInHostRef ref, CFStringRef key, CFPropertyListRef *out) -> OSStatus {
            std::lock_guard<std::mutex> lock(From(ref)->mutex);
            *out = CFBridgingRetain(From(ref)->storage[(__bridge NSString *)key]);
            return 0;
        };
        interface.WriteToStorage = [](AudioServerPlugInHostRef ref, CFStringRef key, CFPropertyListRef value) -> OSStatus {
            std::lock_guard<std::mutex> lock(From(ref)->mutex);
            From(ref)->storage[(__bridge NSString *)key] = (__bridge id)value;
            return 0;
        };
        interface.DeleteFromStorage = [](AudioServerPlugInHostRef ref, CFStringRef key) -> OSStatus {
            std::lock_guard<std::mutex> lock(From(ref)->mutex);
            [From(ref)->storage removeObjectForKey:(__bridge NSString *)key];
            return 0;
        };
        // As the audio service does: later, on another thread, once the
        // device's IO has stopped. Or only when the test says so.
        interface.RequestDeviceConfigurationChange = [](AudioServerPlugInHostRef ref, AudioObjectID device, UInt64 action, void *info) -> OSStatus {
            FakeHost *host = From(ref);
            std::lock_guard<std::mutex> lock(host->mutex);
            host->requested++;
            if (host->holdChanges) {
                host->held.push_back({device, action, info});
            } else {
                host->PerformLater({device, action, info});
            }
            return 0;
        };
    }

    struct Change { AudioObjectID device; UInt64 action; void *info; };
    AudioServerPlugInDriverRef driver = nullptr;
    bool holdChanges = false;
    std::vector<Change> held;
    int requested = 0;

    void PerformLater(Change change) {
        AudioServerPlugInDriverRef target = driver;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            (*target)->PerformDeviceConfigurationChange(target, change.device, change.action, change.info);
        });
    }

    /// The changes asked for while they were held, made now.
    void Release() {
        std::lock_guard<std::mutex> lock(mutex);
        holdChanges = false;
        for (auto &change : held) PerformLater(change);
        held.clear();
    }

    /// The changes asked for while they were held, given up on now.
    void Abort() {
        std::lock_guard<std::mutex> lock(mutex);
        for (auto &change : held) (*driver)->AbortDeviceConfigurationChange(driver, change.device, change.action, change.info);
        held.clear();
    }

    int Requested() {
        std::lock_guard<std::mutex> lock(mutex);
        return requested;
    }

    bool Saw(AudioObjectID object, AudioObjectPropertySelector selector) {
        std::lock_guard<std::mutex> lock(mutex);
        for (auto &change : changes) if (change.first == object && change.second == selector) return true;
        return false;
    }
};

@interface DriverTests : XCTestCase
@end

@implementation DriverTests {
    FakeHost *_host;
    AudioServerPlugInDriverRef _driver;
    NSURL *_folder;
}

- (NSURL *)built {
    NSURL *products = [NSBundle bundleForClass:self.class].bundleURL.URLByDeletingLastPathComponent;
    return [products URLByAppendingPathComponent:@"WavelaneAudio.driver"];
}

/// A copy under a new path is a driver that has never run.
- (AudioServerPlugInDriverRef)loadFreshDriver {
    NSURL *copy = [_folder URLByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"driver"]];
    NSError *error = nil;
    XCTAssertTrue([NSFileManager.defaultManager copyItemAtURL:[self built] toURL:copy error:&error], @"%@", error);
    void *library = dlopen([copy URLByAppendingPathComponent:@"Contents/MacOS/WavelaneAudio"].fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    XCTAssertTrue(library != nullptr, @"%s", dlerror());
    auto *entry = (void *(*)(CFAllocatorRef, CFUUIDRef))dlsym(library, "WavelaneDriverEntryPoint");
    XCTAssertTrue(entry != nullptr);
    XCTAssertTrue(entry(nullptr, kAudioServerPlugInDriverInterfaceUUID) == nullptr, @"only for its own type");
    return [self driverFrom:(IUnknownVTbl **)entry(nullptr, kAudioServerPlugInTypeUUID)];
}

- (AudioServerPlugInDriverRef)driverFrom:(IUnknownVTbl **)unknown {
    XCTAssertTrue(unknown != nullptr);
    AudioServerPlugInDriverRef driver = nullptr;
    (*unknown)->QueryInterface(unknown, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), (LPVOID *)&driver);
    XCTAssertTrue(driver != nullptr);
    return driver;
}

/// As the audio service finds it: by the type in Info.plist.
- (void)testTheBundleSaysWhatItIs {
    CFBundleRef bundle = CFBundleCreate(nullptr, (__bridge CFURLRef)[self built]);
    XCTAssertTrue(bundle != nullptr);
    CFArrayRef factories = CFPlugInFindFactoriesForPlugInTypeInPlugIn(kAudioServerPlugInTypeUUID, CFBundleGetPlugIn(bundle));
    XCTAssertEqual(CFArrayGetCount(factories), 1);
    [self driverFrom:(IUnknownVTbl **)CFPlugInInstanceCreate(
        nullptr, (CFUUIDRef)CFArrayGetValueAtIndex(factories, 0), kAudioServerPlugInTypeUUID)];
    CFRelease(factories);
}

- (void)setUp {
    self.continueAfterFailure = NO;
    _folder = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
    [NSFileManager.defaultManager createDirectoryAtURL:_folder withIntermediateDirectories:YES attributes:nil error:nil];
    _host = new FakeHost();
    [self start];
}

- (void)start {
    _driver = [self loadFreshDriver];
    _host->driver = _driver;
    XCTAssertEqual((*_driver)->Initialize(_driver, &_host->interface), 0);
}

- (void)tearDown {
    [NSFileManager.defaultManager removeItemAtURL:_folder error:nil];
}

#pragma mark Talking to it

- (NSString *)string:(AudioObjectPropertySelector)selector of:(AudioObjectID)object {
    AudioObjectPropertyAddress address = {selector, kAudioObjectPropertyScopeGlobal, 0};
    CFStringRef value = nullptr;
    UInt32 size = 0;
    XCTAssertEqual((*_driver)->GetPropertyData(_driver, object, 0, &address, 0, nullptr, sizeof(value), &size, &value), 0);
    return CFBridgingRelease(value);
}

- (UInt32)number:(AudioObjectPropertySelector)selector of:(AudioObjectID)object scope:(AudioObjectPropertyScope)scope {
    AudioObjectPropertyAddress address = {selector, scope, 0};
    UInt32 value = 0, size = 0;
    XCTAssertEqual((*_driver)->GetPropertyData(_driver, object, 0, &address, 0, nullptr, sizeof(value), &size, &value), 0);
    return value;
}

- (std::vector<AudioObjectID>)objects:(AudioObjectPropertySelector)selector of:(AudioObjectID)object scope:(AudioObjectPropertyScope)scope {
    AudioObjectPropertyAddress address = {selector, scope, 0};
    UInt32 size = 0;
    XCTAssertEqual((*_driver)->GetPropertyDataSize(_driver, object, 0, &address, 0, nullptr, &size), 0);
    std::vector<AudioObjectID> ids(size / sizeof(AudioObjectID));
    if (size > 0) {
        XCTAssertEqual((*_driver)->GetPropertyData(_driver, object, 0, &address, 0, nullptr, size, &size, ids.data()), 0);
    }
    return ids;
}

/// The devices the user can see: one that went is hidden, not taken out.
- (std::vector<AudioObjectID>)shown {
    std::vector<AudioObjectID> shown;
    for (AudioObjectID device : [self devices]) {
        if ([self number:kAudioDevicePropertyIsHidden of:device scope:kAudioObjectPropertyScopeGlobal] == 0) shown.push_back(device);
    }
    return shown;
}

- (std::vector<AudioObjectID>)devices {
    return [self objects:kAudioPlugInPropertyDeviceList of:kAudioObjectPlugInObject scope:kAudioObjectPropertyScopeGlobal];
}

- (OSStatus)setText:(NSString *)text {
    AudioObjectPropertyAddress address = {kList, kAudioObjectPropertyScopeGlobal, 0};
    CFStringRef value = (__bridge CFStringRef)text;
    return (*_driver)->SetPropertyData(_driver, kAudioObjectPlugInObject, 0, &address, 0, nullptr, sizeof(value), &value);
}

- (void)setList:(NSArray *)list {
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:list format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
    XCTAssertEqual([self setText:[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]], 0);
}

- (NSArray *)list {
    NSData *data = [[self string:kList of:kAudioObjectPlugInObject] dataUsingEncoding:NSUTF8StringEncoding];
    return [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
}

static NSDictionary *Device(NSString *id, NSString *name, int channels, BOOL open) {
    return @{@"uid": [@"dev.wavelane.virtual." stringByAppendingString:id], @"name": name, @"channels": @(channels), @"open": @(open)};
}

- (void)waitUntil:(BOOL (^)(void))condition {
    [self waitUntil:condition seconds:5];
}

- (void)waitUntil:(BOOL (^)(void))condition seconds:(NSTimeInterval)seconds {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!condition()) {
        if (deadline.timeIntervalSinceNow < 0) { XCTFail(@"waited in vain"); return; }
        [NSThread sleepForTimeInterval:0.01];
    }
}

- (AudioObjectID)oneDevice:(NSDictionary *)device {
    [self setList:@[device]];
    return [self theOneShown];
}

/// The one device shown, once there is exactly one. The list can be empty for
/// a moment while one device is hidden and the next shown, so it is read once
/// per try and never indexed blind.
- (AudioObjectID)theOneShown {
    __block AudioObjectID found = 0;
    [self waitUntil:^BOOL {
        auto shown = [self shown];
        if (shown.size() != 1) return NO;
        found = shown[0];
        return YES;
    }];
    return found;
}

#pragma mark Sound

- (void)open:(AudioObjectID)device client:(UInt32)client bundle:(NSString *)bundle {
    AudioServerPlugInClientInfo info = {client, (pid_t)(1000 + client), true, (__bridge CFStringRef)bundle};
    XCTAssertEqual((*_driver)->AddDeviceClient(_driver, device, &info), 0);
    XCTAssertEqual((*_driver)->StartIO(_driver, device, client), 0);
}

- (AudioObjectID)stream:(AudioObjectID)device scope:(AudioObjectPropertyScope)scope {
    auto streams = [self objects:kAudioDevicePropertyStreams of:device scope:scope];
    XCTAssertEqual(streams.size(), 1u);
    return streams[0];
}

- (void)operation:(UInt32)operation device:(AudioObjectID)device client:(UInt32)client at:(double)moment buffer:(std::vector<float> &)buffer channels:(UInt32)channels {
    const bool input = operation == kAudioServerPlugInIOOperationReadInput;
    const AudioObjectID stream = [self stream:device scope:input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput];
    Boolean will = false, inPlace = false;
    XCTAssertEqual((*_driver)->WillDoIOOperation(_driver, device, client, operation, &will, &inPlace), 0);
    XCTAssertTrue(will && inPlace);
    AudioServerPlugInIOCycleInfo cycle = {};
    cycle.mInputTime.mSampleTime = moment;
    cycle.mOutputTime.mSampleTime = moment;
    XCTAssertEqual((*_driver)->DoIOOperation(_driver, device, stream, client, operation, (UInt32)(buffer.size() / channels), &cycle, buffer.data(), nullptr), 0);
}

/// What the audio service does in one cycle: every client's sound is
/// processed by itself, all of it is mixed, and the mix is written.
- (void)play:(std::map<UInt32, std::vector<float>>)clients on:(AudioObjectID)device at:(double)moment channels:(UInt32)channels {
    std::vector<float> mix;
    for (auto &[client, sound] : clients) {
        [self operation:kAudioServerPlugInIOOperationProcessOutput device:device client:client at:moment buffer:sound channels:channels];
        mix.resize(sound.size());
        for (size_t i = 0; i < sound.size(); i++) mix[i] += sound[i];
    }
    [self operation:kAudioServerPlugInIOOperationWriteMix device:device client:clients.begin()->first at:moment buffer:mix channels:channels];
}

- (std::vector<float>)record:(AudioObjectID)device client:(UInt32)client at:(double)moment frames:(size_t)frames channels:(UInt32)channels {
    std::vector<float> buffer(frames * channels, 9);
    [self operation:kAudioServerPlugInIOOperationReadInput device:device client:client at:moment buffer:buffer channels:channels];
    return buffer;
}

static std::vector<float> Noise(size_t count, unsigned seed = 1) {
    std::vector<float> result(count);
    for (auto &sample : result) { seed = seed * 1103515245u + 12345u; sample = (int)(seed >> 8) / 16777216.0f - 0.5f; }
    return result;
}

static bool Silent(const std::vector<float> &sound) {
    for (float sample : sound) if (sample != 0) return false;
    return true;
}

static NSString *const kUs = @"dev.wavelane.app";

#pragma mark Tests: the list

- (void)testStartsWithNoDevicesAndSaysItsVersion {
    XCTAssertEqual([self devices].size(), 0u);
    XCTAssertEqualObjects([self string:kVersion of:kAudioObjectPlugInObject], @"1");
    XCTAssertEqualObjects([self list], @[]);
}

- (void)testADeviceOfTheListAppears {
    NSDictionary *wanted = Device(@"a", @"מיקס לשידור", 4, NO);
    AudioObjectID device = [self oneDevice:wanted];
    XCTAssertEqualObjects([self list], @[wanted]);
    XCTAssertEqualObjects([self string:kAudioDevicePropertyDeviceUID of:device], wanted[@"uid"]);
    XCTAssertEqualObjects([self string:kAudioObjectPropertyName of:device], @"מיקס לשידור");
    XCTAssertEqual([self number:kAudioDevicePropertyTransportType of:device scope:kAudioObjectPropertyScopeGlobal], (UInt32)kAudioDeviceTransportTypeVirtual);
    for (AudioObjectPropertyScope scope : {kAudioObjectPropertyScopeInput, kAudioObjectPropertyScopeOutput}) {
        AudioObjectPropertyAddress address = {kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal, 0};
        AudioStreamBasicDescription format = {};
        UInt32 size = 0;
        XCTAssertEqual((*_driver)->GetPropertyData(_driver, [self stream:device scope:scope], 0, &address, 0, nullptr, sizeof(format), &size, &format), 0);
        XCTAssertEqual(format.mChannelsPerFrame, 4u);
        XCTAssertEqual(format.mSampleRate, 48000);
        XCTAssertTrue(format.mFormatFlags & kAudioFormatFlagIsFloat);
    }
    XCTAssertTrue(_host->Saw(kAudioObjectPlugInObject, kAudioPlugInPropertyDeviceList));
}

- (void)testANewNameAndDoorKeepTheDevice {
    AudioObjectID device = [self oneDevice:Device(@"a", @"One", 2, NO)];
    XCTAssertEqual([self number:kAudioDevicePropertyDeviceCanBeDefaultDevice of:device scope:kAudioObjectPropertyScopeOutput], 0u);
    XCTAssertEqual([self number:kAudioDevicePropertyDeviceCanBeDefaultDevice of:device scope:kAudioObjectPropertyScopeInput], 1u);
    [self setList:@[Device(@"a", @"Two", 2, YES)]];
    [self waitUntil:^{ return (BOOL)([self number:kAudioDevicePropertyDeviceCanBeDefaultDevice of:device scope:kAudioObjectPropertyScopeOutput] == 1); }];
    XCTAssertEqualObjects([self string:kAudioObjectPropertyName of:device], @"Two");
    XCTAssertEqual([self devices][0], device);
    XCTAssertTrue(_host->Saw(device, kAudioObjectPropertyName));
    XCTAssertTrue(_host->Saw(device, kAudioDevicePropertyDeviceCanBeDefaultDevice));
}

/// The same, for waiting: while the audio service swaps a device's streams,
/// a stream just listed may already be gone, which is no failure yet.
- (UInt32)channelsNowOf:(AudioObjectID)device scope:(AudioObjectPropertyScope)scope {
    auto streams = [self objects:kAudioDevicePropertyStreams of:device scope:scope];
    if (streams.size() != 1) return 0;
    AudioObjectPropertyAddress address = {kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal, 0};
    AudioStreamBasicDescription format = {};
    UInt32 size = 0;
    if ((*_driver)->GetPropertyData(_driver, streams[0], 0, &address, 0, nullptr, sizeof(format), &size, &format) != 0) return 0;
    return format.mChannelsPerFrame;
}

- (UInt32)channelsOf:(AudioObjectID)device scope:(AudioObjectPropertyScope)scope {
    AudioObjectPropertyAddress address = {kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal, 0};
    AudioStreamBasicDescription format = {};
    UInt32 size = 0;
    XCTAssertEqual((*_driver)->GetPropertyData(_driver, [self stream:device scope:scope], 0, &address, 0, nullptr, sizeof(format), &size, &format), 0);
    return format.mChannelsPerFrame;
}

- (UInt32)layoutChannelsOf:(AudioObjectID)device scope:(AudioObjectPropertyScope)scope {
    AudioObjectPropertyAddress address = {kAudioDevicePropertyPreferredChannelLayout, scope, 0};
    UInt32 size = 0;
    XCTAssertEqual((*_driver)->GetPropertyDataSize(_driver, device, 0, &address, 0, nullptr, &size), 0);
    std::vector<UInt8> bytes(size);
    XCTAssertEqual((*_driver)->GetPropertyData(_driver, device, 0, &address, 0, nullptr, size, &size, bytes.data()), 0);
    return ((AudioChannelLayout *)bytes.data())->mNumberChannelDescriptions;
}

- (void)testAnotherSizeKeepsTheDevice {
    AudioObjectID device = [self oneDevice:Device(@"a", @"One", 2, NO)];
    [self setList:@[Device(@"a", @"One", 16, NO)]];
    [self waitUntil:^{ return (BOOL)([self channelsNowOf:device scope:kAudioObjectPropertyScopeOutput] == 16); }];
    XCTAssertEqual([self devices].size(), 1u);
    XCTAssertEqual([self devices][0], device);
    XCTAssertEqual([self channelsOf:device scope:kAudioObjectPropertyScopeInput], 16u);
    XCTAssertEqual([self layoutChannelsOf:device scope:kAudioObjectPropertyScopeOutput], 16u);
    XCTAssertEqual([self layoutChannelsOf:device scope:kAudioObjectPropertyScopeInput], 16u);
    XCTAssertTrue(_host->Saw(device, kAudioDevicePropertyStreamConfiguration));
    XCTAssertTrue(_host->Saw(device, kAudioDevicePropertyPreferredChannelLayout));
    XCTAssertEqualObjects([self list], @[Device(@"a", @"One", 16, NO)]);
}

/// The bug this is for: the device changed under an app in the middle of
/// its IO. Now the audio service is asked, and nothing changes until it
/// has stopped the IO and says so.
- (void)testAnotherSizeWaitsForTheAudioServiceToStopIO {
    AudioObjectID device = [self oneDevice:Device(@"a", @"D", 2, NO)];
    [self open:device client:1 bundle:kUs];
    _host->holdChanges = true;
    [self setList:@[Device(@"a", @"D", 8, NO)]];
    [self waitUntil:^{ return (BOOL)(self->_host->Requested() > 0); }];
    // Asked, not done: the sound still goes through in two channels.
    XCTAssertEqual([self channelsOf:device scope:kAudioObjectPropertyScopeOutput], 2u);
    auto stereo = Noise(512 * 2, 3);
    [self play:{{1, stereo}} on:device at:0 channels:2];
    XCTAssertTrue([self record:device client:1 at:0 frames:512 channels:2] == stereo);
    // The audio service stops the IO, then lets the change through.
    XCTAssertEqual((*_driver)->StopIO(_driver, device, 1), 0);
    _host->Release();
    [self waitUntil:^{ return (BOOL)([self channelsNowOf:device scope:kAudioObjectPropertyScopeOutput] == 8); }];
    XCTAssertEqual([self devices][0], device);
    XCTAssertEqual((*_driver)->StartIO(_driver, device, 1), 0);
    XCTAssertTrue(Silent([self record:device client:1 at:0 frames:512 channels:8]), @"nothing of before");
    auto wide = Noise(512 * 8, 4);
    [self play:{{1, wide}} on:device at:512 channels:8];
    XCTAssertTrue([self record:device client:1 at:512 frames:512 channels:8] == wide);
}

- (void)testSizesAskedOneAfterAnotherEndAtTheLast {
    AudioObjectID device = [self oneDevice:Device(@"a", @"D", 2, NO)];
    _host->holdChanges = true;
    [self setList:@[Device(@"a", @"D", 8, NO)]];
    [self waitUntil:^{ return (BOOL)(self->_host->Requested() == 1); }];
    [self setList:@[Device(@"a", @"D", 4, NO)]];
    [self waitUntil:^{ return (BOOL)(self->_host->Requested() == 2); }];
    // The size it has: nothing more to ask for, and what waits will change
    // nothing.
    [self setList:@[Device(@"a", @"D", 2, NO)]];
    [self setList:@[Device(@"a", @"D", 6, NO)]];
    [self waitUntil:^{ return (BOOL)(self->_host->Requested() == 3); }];
    _host->Release();
    [self waitUntil:^{ return (BOOL)([self channelsNowOf:device scope:kAudioObjectPropertyScopeOutput] == 6); }];
    [NSThread sleepForTimeInterval:0.1];
    XCTAssertEqual(_host->Requested(), 3);
    XCTAssertEqual([self channelsOf:device scope:kAudioObjectPropertyScopeOutput], 6u);
    XCTAssertEqual([self channelsOf:device scope:kAudioObjectPropertyScopeInput], 6u);
    XCTAssertEqual([self layoutChannelsOf:device scope:kAudioObjectPropertyScopeOutput], 6u);
}

- (void)testASizeAskedForAndTakenBackChangesNothing {
    AudioObjectID device = [self oneDevice:Device(@"a", @"D", 2, NO)];
    _host->holdChanges = true;
    [self setList:@[Device(@"a", @"D", 8, NO)]];
    [self waitUntil:^{ return (BOOL)(self->_host->Requested() == 1); }];
    [self setList:@[Device(@"a", @"D", 2, NO)]];
    [NSThread sleepForTimeInterval:0.1];
    _host->Release();
    [NSThread sleepForTimeInterval:0.1];
    XCTAssertEqual(_host->Requested(), 1);
    XCTAssertEqual([self channelsOf:device scope:kAudioObjectPropertyScopeOutput], 2u);
    XCTAssertFalse(_host->Saw(device, kAudioDevicePropertyStreamConfiguration));
}

/// A device that goes while its change waits may still be in the middle of
/// its IO: the change is not made behind the audio service's back.
- (void)testAChangeTheAudioServiceGivesUpOnIsAskedForAgain {
    AudioObjectID device = [self oneDevice:Device(@"a", @"D", 2, NO)];
    _host->holdChanges = true;
    [self setList:@[Device(@"a", @"D", 8, NO)]];
    [self waitUntil:^{ return (BOOL)(self->_host->Requested() == 1); }];
    _host->Abort();
    _host->holdChanges = false;
    XCTAssertEqual([self channelsOf:device scope:kAudioObjectPropertyScopeOutput], 2u);
    // The same list again.
    [self setList:@[Device(@"a", @"D", 8, NO)]];
    [self waitUntil:^{ return (BOOL)([self channelsNowOf:device scope:kAudioObjectPropertyScopeOutput] == 8); }];
    XCTAssertEqual(_host->Requested(), 2);
    XCTAssertEqual([self channelsOf:device scope:kAudioObjectPropertyScopeInput], 8u);
}

/// A device that goes while a change of its size waits is hidden, not taken
/// out: the IO going on still sees the old size until the audio service
/// stops it for the change.
- (void)testADeviceThatGoesWhileAChangeWaitsIsHiddenAndStillWhole {
    AudioObjectID device = [self oneDevice:Device(@"a", @"D", 2, NO)];
    [self open:device client:1 bundle:kUs];
    _host->holdChanges = true;
    [self setList:@[Device(@"a", @"D", 8, NO)]];
    [self waitUntil:^{ return (BOOL)(self->_host->Requested() > 0); }];
    [self setList:@[]];
    [self waitUntil:^{ return (BOOL)([self shown].size() == 0); }];
    XCTAssertEqual([self devices].size(), 1u);
    XCTAssertEqual([self channelsOf:device scope:kAudioObjectPropertyScopeOutput], 2u);
    // Its IO goes on in the old size, silent now that it is off.
    auto stereo = Noise(512 * 2, 5);
    [self play:{{1, stereo}} on:device at:0 channels:2];
    XCTAssertTrue(Silent([self record:device client:1 at:0 frames:512 channels:2]));
    XCTAssertEqual((*_driver)->StopIO(_driver, device, 1), 0);
    _host->Release();
    // Back: the same device, in sight, in the size asked for.
    [self setList:@[Device(@"a", @"D", 8, NO)]];
    [self waitUntil:^{ return (BOOL)([self shown].size() == 1); }];
    XCTAssertEqual([self theOneShown], device);
    [self waitUntil:^{ return (BOOL)([self channelsNowOf:device scope:kAudioObjectPropertyScopeOutput] == 8); }];
    XCTAssertEqual([self channelsOf:device scope:kAudioObjectPropertyScopeInput], 8u);
}

/// Off and on again: the audio service once hung when a device was taken out
/// and one with the same UID put back. Now it is the same device, hidden and
/// shown, and never a default while hidden.
- (void)testADeviceThatGoesIsHiddenAndComesBackTheSame {
    AudioObjectID device = [self oneDevice:Device(@"a", @"D", 2, YES)];
    [self open:device client:1 bundle:kUs];
    [self setList:@[]];
    [self waitUntil:^{ return (BOOL)([self shown].size() == 0); }];
    XCTAssertTrue(_host->Saw(device, kAudioDevicePropertyIsHidden));
    XCTAssertEqual([self number:kAudioDevicePropertyDeviceIsAlive of:device scope:kAudioObjectPropertyScopeGlobal], 1u);
    XCTAssertEqual([self number:kAudioDevicePropertyDeviceCanBeDefaultDevice of:device scope:kAudioObjectPropertyScopeOutput], 0u);
    XCTAssertEqual([self number:kAudioDevicePropertyDeviceCanBeDefaultDevice of:device scope:kAudioObjectPropertyScopeInput], 0u);
    XCTAssertTrue([[self string:kStatus of:kAudioObjectPlugInObject] containsString:@"dev.wavelane.virtual.a hidden"]);
    // Whoever is in the middle of using it goes on.
    std::vector<float> buffer(512 * 2);
    [self operation:kAudioServerPlugInIOOperationReadInput device:device client:1 at:0 buffer:buffer channels:2];
    XCTAssertEqual((*_driver)->StopIO(_driver, device, 1), 0);
    [self setList:@[Device(@"a", @"D", 4, YES)]];
    [self waitUntil:^{ return (BOOL)([self shown].size() == 1); }];
    XCTAssertEqual([self devices].size(), 1u);
    XCTAssertEqual([self theOneShown], device);
    XCTAssertEqual([self number:kAudioDevicePropertyDeviceCanBeDefaultDevice of:device scope:kAudioObjectPropertyScopeOutput], 1u);
    XCTAssertEqual([self number:kAudioDevicePropertyDeviceCanBeDefaultDevice of:device scope:kAudioObjectPropertyScopeInput], 1u);
    XCTAssertFalse([[self string:kStatus of:kAudioObjectPlugInObject] containsString:@"hidden"]);
    [self waitUntil:^{ return (BOOL)([self channelsNowOf:device scope:kAudioObjectPropertyScopeOutput] == 4); }];
}

- (void)testADeviceLeftOutOfTheListIsHidden {
    [self setList:@[Device(@"a", @"One", 2, NO), Device(@"b", @"Two", 2, NO)]];
    [self waitUntil:^{ return (BOOL)([self shown].size() == 2); }];
    [self setList:@[Device(@"b", @"Two", 2, NO)]];
    [self waitUntil:^{ return (BOOL)([self shown].size() == 1); }];
    XCTAssertEqualObjects([self string:kAudioObjectPropertyName of:[self theOneShown]], @"Two");
    [self setList:@[]];
    [self waitUntil:^{ return (BOOL)([self shown].size() == 0); }];
}

/// A device that went is not remembered: after a restart it is not there.
- (void)testAHiddenDeviceIsGoneAfterARestart {
    [self setList:@[Device(@"a", @"One", 2, NO), Device(@"b", @"Two", 2, NO)]];
    [self waitUntil:^{ return (BOOL)([self shown].size() == 2); }];
    [self setList:@[Device(@"b", @"Two", 2, NO)]];
    [self waitUntil:^{ return (BOOL)([self shown].size() == 1); }];
    [self waitUntil:^{
        std::lock_guard<std::mutex> lock(self->_host->mutex);
        id value = [[self->_host->storage allValues] firstObject];
        NSString *text = [value isKindOfClass:NSData.class] ? [[NSString alloc] initWithData:value encoding:NSUTF8StringEncoding] : [value description];
        return (BOOL)([text containsString:@"Two"] && ![text containsString:@"One"]);
    }];
    [self start];
    XCTAssertEqual([self devices].size(), 1u);
}

- (void)testDevicesAreBackAfterARestart {
    [self oneDevice:Device(@"a", @"Kept", 6, YES)];
    [self waitUntil:^{ std::lock_guard<std::mutex> lock(self->_host->mutex); return (BOOL)(self->_host->storage.count == 1); }];
    [self start];
    XCTAssertEqual([self devices].size(), 1u);
    XCTAssertEqualObjects([self list], @[Device(@"a", @"Kept", 6, YES)]);
}

- (void)testWhatIsNoListChangesNothing {
    NSDictionary *kept = Device(@"a", @"Kept", 2, NO);
    AudioObjectID device = [self oneDevice:kept];
    for (NSString *text in @[@"", @"hello", @"<plist><dict/></plist>", @"<plist><array>"]) {
        [self setText:text];
    }
    [NSThread sleepForTimeInterval:0.1];
    XCTAssertEqualObjects([self list], @[kept]);
    XCTAssertEqual([self devices][0], device);
}

- (void)testWhatIsOutOfRangeIsBroughtBack {
    NSMutableArray *list = [NSMutableArray arrayWithArray:@[
        @"not a device",
        @{@"uid": @"com.apple.something", @"name": @"Not ours", @"channels": @2},
        @{@"uid": @"dev.wavelane.virtual.", @"name": @"No name of its own"},
        @{@"uid": @7},
        Device(@"many", @"", 5000, NO),
        Device(@"none", [@"" stringByPaddingToLength:500 withString:@"x" startingAtIndex:0], -3, NO),
        Device(@"many", @"Again", 2, NO),
    ]];
    for (int i = 0; i < 40; i++) [list addObject:Device([NSString stringWithFormat:@"n%d", i], @"N", 1, NO)];
    [self setList:list];
    [self waitUntil:^{ return (BOOL)([self devices].size() == 16); }];
    NSArray *kept = [self list];
    XCTAssertEqual(kept.count, 16u);
    XCTAssertEqualObjects(kept[0], Device(@"many", @"Virtual Device", 64, NO));
    XCTAssertEqualObjects(kept[1][@"channels"], @1);
    XCTAssertEqual([kept[1][@"name"] length], 128u);
}

#pragma mark Tests: the sound

- (void)testWhatGoesInComesOutBitForBit {
    for (UInt32 channels : {1u, 2u, 64u}) {
        AudioObjectID device = [self oneDevice:Device([NSString stringWithFormat:@"c%u", channels], @"D", channels, NO)];
        NSString *uid = [NSString stringWithFormat:@"c%u", channels];
        [self waitUntil:^BOOL {
            auto shown = [self shown];
            return shown.size() == 1 && [[self string:kAudioDevicePropertyDeviceUID of:shown[0]] hasSuffix:uid];
        }];
        device = [self theOneShown];
        [self open:device client:1 bundle:kUs];
        [self open:device client:2 bundle:@"com.apple.QuickTimePlayerX"];
        // Long enough to go round the memory twice, in pieces that do not
        // divide it.
        const size_t frames = 480;
        for (int cycle = 0; cycle < 80; cycle++) {
            auto sound = Noise(frames * channels, cycle + 1);
            [self play:{{1, sound}} on:device at:cycle * frames channels:channels];
            XCTAssertTrue([self record:device client:2 at:cycle * frames frames:frames channels:channels] == sound, @"cycle %d", cycle);
        }
    }
}

- (void)testAClosedDeviceLetsOnlyUsIn {
    AudioObjectID device = [self oneDevice:Device(@"a", @"D", 2, NO)];
    [self open:device client:1 bundle:kUs];
    [self open:device client:2 bundle:@"com.apple.Safari"];
    [self open:device client:3 bundle:nil];
    auto ours = Noise(1024, 1), theirs = Noise(1024, 2);
    [self play:{{1, ours}, {2, theirs}, {3, theirs}} on:device at:0 channels:2];
    XCTAssertTrue([self record:device client:2 at:0 frames:512 channels:2] == ours);
    NSString *status = [self string:kStatus of:kAudioObjectPlugInObject];
    XCTAssertTrue([status containsString:@"com.apple.Safari pid=1002 heard=0 silenced=1"], @"%@", status);
    XCTAssertTrue([status containsString:@"dev.wavelane.app pid=1001 heard=1 silenced=0"], @"%@", status);
}

- (void)testAnOpenDeviceLetsEverybodyInAtOnce {
    AudioObjectID device = [self oneDevice:Device(@"a", @"D", 2, NO)];
    [self open:device client:2 bundle:@"com.apple.Safari"];
    auto theirs = Noise(1024, 2);
    [self play:{{2, theirs}} on:device at:0 channels:2];
    XCTAssertTrue(Silent([self record:device client:2 at:0 frames:512 channels:2]));
    [self setList:@[Device(@"a", @"D", 2, YES)]];
    [self waitUntil:^{ return (BOOL)([self number:kAudioDevicePropertyDeviceCanBeDefaultDevice of:device scope:kAudioObjectPropertyScopeOutput] == 1); }];
    [self play:{{2, theirs}} on:device at:512 channels:2];
    XCTAssertTrue([self record:device client:2 at:512 frames:512 channels:2] == theirs);
}

/// Off is off: whoever still has a hidden device open hears nothing, and
/// what they play goes nowhere; shown again, it carries sound again.
- (void)testAHiddenDeviceLetsNothingThrough {
    AudioObjectID device = [self oneDevice:Device(@"a", @"D", 2, YES)];
    [self open:device client:1 bundle:kUs];
    [self open:device client:2 bundle:@"com.apple.Safari"];
    [self setList:@[]];
    [self waitUntil:^{ return (BOOL)([self shown].size() == 0); }];
    auto ours = Noise(1024, 3);
    auto theirs = Noise(1024, 4);
    [self play:{{1, ours}, {2, theirs}} on:device at:0 channels:2];
    XCTAssertTrue(Silent([self record:device client:1 at:0 frames:512 channels:2]));
    XCTAssertTrue(Silent([self record:device client:2 at:0 frames:512 channels:2]));
    [self setList:@[Device(@"a", @"D", 2, YES)]];
    [self waitUntil:^{ return (BOOL)([self shown].size() == 1); }];
    [self play:{{2, theirs}} on:device at:512 channels:2];
    XCTAssertTrue([self record:device client:2 at:512 frames:512 channels:2] == theirs);
}

/// Hidden devices are kept, so new ones asked for again and again stop
/// being made at a limit instead of piling up.
- (void)testNewDevicesStopAtALimit {
    for (int round = 0; round < 6; round++) {
        NSMutableArray *list = [NSMutableArray array];
        for (int index = 0; index < 16; index++) {
            [list addObject:Device([NSString stringWithFormat:@"r%d-%d", round, index], @"D", 1, NO)];
        }
        [self setList:list];
        const size_t made = std::min<size_t>(64, 16 * (round + 1));
        [self waitUntil:^{ return (BOOL)([self devices].size() >= made); }];
    }
    [NSThread sleepForTimeInterval:0.2];
    XCTAssertEqual([self devices].size(), 64u);
    // One already made can still come back.
    [self setList:@[Device(@"r0-0", @"D", 1, NO)]];
    [self waitUntil:^{ return (BOOL)([self shown].size() == 1); }];
}

- (void)testSilenceBeforeAfterAndInABreak {
    AudioObjectID device = [self oneDevice:Device(@"a", @"D", 2, NO)];
    [self open:device client:1 bundle:kUs];
    XCTAssertTrue(Silent([self record:device client:1 at:0 frames:512 channels:2]));
    auto first = Noise(1024, 1);
    [self play:{{1, first}} on:device at:0 channels:2];
    XCTAssertTrue(Silent([self record:device client:1 at:512 frames:512 channels:2]), @"not written yet");
    // The player pauses for less than the memory holds, and goes on.
    [self play:{{1, first}} on:device at:8192 channels:2];
    XCTAssertTrue(Silent([self record:device client:1 at:4096 frames:512 channels:2]), @"the break");
    XCTAssertTrue([self record:device client:1 at:8192 frames:512 channels:2] == first);
    XCTAssertTrue(Silent([self record:device client:1 at:8192 + 16384 frames:512 channels:2]), @"long after");
}

- (void)testTheLastRecordingIsNotHeardInTheNext {
    AudioObjectID device = [self oneDevice:Device(@"a", @"D", 2, NO)];
    [self open:device client:1 bundle:kUs];
    [self play:{{1, Noise(4096, 1)}} on:device at:0 channels:2];
    XCTAssertEqual((*_driver)->StopIO(_driver, device, 1), 0);
    XCTAssertEqual((*_driver)->StartIO(_driver, device, 1), 0);
    XCTAssertTrue(Silent([self record:device client:1 at:0 frames:512 channels:2]));
}

@end
