#include "LoopbackDevice.hpp"

#include <CoreAudio/AudioHardware.h>

#include <cstring>

namespace wavelane {

namespace {

AudioStreamBasicDescription Format(uint32_t channels)
{
    AudioStreamBasicDescription format = {};
    format.mSampleRate = LoopbackDevice::kSampleRate;
    format.mFormatID = kAudioFormatLinearPCM;
    format.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    format.mBitsPerChannel = 32;
    format.mChannelsPerFrame = channels;
    format.mBytesPerFrame = static_cast<UInt32>(sizeof(Float32)) * channels;
    format.mFramesPerPacket = 1;
    format.mBytesPerPacket = format.mBytesPerFrame;
    return format;
}

/// The device whose change the audio service is letting through on this
/// thread, if any. A change may also be run elsewhere: libASPL runs the ones
/// still waiting at once when a device leaves the list, while its IO may
/// still go on.
thread_local const LoopbackDevice* tChanging = nullptr;

class Control : public aspl::ControlRequestHandler
{
public:
    explicit Control(LoopbackRing& ring) : ring_(ring) {}

    /// The first client starts: the clock begins at nothing, and so must
    /// the memory, or the end of the last session would be heard.
    OSStatus OnStartIO() override
    {
        ring_.Forget();
        return kAudioHardwareNoError;
    }

    std::shared_ptr<aspl::Client> OnAddClient(const aspl::ClientInfo& info) override
    {
        return std::make_shared<LoopbackClient>(info);
    }

private:
    LoopbackRing& ring_;
};

class Transfer : public aspl::IORequestHandler
{
public:
    explicit Transfer(LoopbackRing& ring) : ring_(ring) {}

    void OnWriteMixedOutput(const std::shared_ptr<aspl::Stream>&, Float64, Float64 timestamp,
        const void* bytes, UInt32 bytesCount) override
    {
        ring_.Write(Moment(timestamp), static_cast<const Float32*>(bytes), Frames(bytesCount));
    }

    void OnReadClientInput(const std::shared_ptr<aspl::Client>&, const std::shared_ptr<aspl::Stream>&, Float64,
        Float64 timestamp, void* bytes, UInt32 bytesCount) override
    {
        ring_.Read(Moment(timestamp), static_cast<Float32*>(bytes), Frames(bytesCount));
    }

private:
    static uint64_t Moment(Float64 timestamp) { return timestamp > 0 ? static_cast<uint64_t>(timestamp) : 0; }
    uint64_t Frames(UInt32 bytes) const { return bytes / (sizeof(Float32) * ring_.Channels()); }

    LoopbackRing& ring_;
};

} // namespace

aspl::DeviceParameters LoopbackDevice::Parameters(const DeviceSpec& spec)
{
    aspl::DeviceParameters parameters;
    parameters.Name = spec.name;
    parameters.Manufacturer = WL_MANUFACTURER;
    parameters.DeviceUID = spec.uid;
    parameters.ModelUID = WL_DEVICE_UID_PREFIX "model";
    parameters.SampleRate = kSampleRate;
    parameters.ChannelCount = spec.channels;
    parameters.CanBeDefault = spec.open;
    parameters.CanBeDefaultForSystemSounds = false;
    return parameters;
}

LoopbackDevice::LoopbackDevice(std::shared_ptr<const aspl::Context> context, const DeviceSpec& spec)
    : aspl::Device(std::move(context), Parameters(spec))
    , ring_(spec.channels)
    , wanted_(spec.channels)
    , has_(spec.channels)
    , open_(spec.open)
    , name_(spec.name)
{
}

std::shared_ptr<LoopbackDevice> LoopbackDevice::Make(
    std::shared_ptr<const aspl::Context> context, const DeviceSpec& spec)
{
    auto device = std::make_shared<LoopbackDevice>(std::move(context), spec);
    device->AddStreams(spec.channels);
    device->SetControlHandler(std::make_shared<Control>(device->ring_));
    device->SetIOHandler(std::make_shared<Transfer>(device->ring_));
    return device;
}

// One stream each way. No volume or mute of its own: what goes in is what
// comes out.
void LoopbackDevice::AddStreams(uint32_t channels)
{
    for (const auto direction : {aspl::Direction::Input, aspl::Direction::Output}) {
        aspl::StreamParameters stream;
        stream.Direction = direction;
        stream.Format = Format(channels);
        AddStreamAsync(stream);
    }
}

void LoopbackDevice::Resize(uint32_t channels)
{
    const uint32_t before = wanted_.exchange(channels, std::memory_order_relaxed);
    if (has_.load(std::memory_order_relaxed) == channels) {
        return; // a change still waiting will now leave it as it is
    }
    if (before == channels && asked_.load(std::memory_order_relaxed) > 0) {
        return; // already asked for
    }
    asked_.fetch_add(1, std::memory_order_relaxed);
    // Every change makes the device what is wanted when it is made: so the
    // last one asked for is what stays, and the others change nothing.
    RequestConfigurationChange([this] {
        Settle();
        Reshape();
    });
}

void LoopbackDevice::Settle()
{
    uint32_t asked = asked_.load(std::memory_order_relaxed);
    while (asked > 0 && !asked_.compare_exchange_weak(asked, asked - 1, std::memory_order_relaxed)) {
    }
}

OSStatus LoopbackDevice::PerformConfigurationChange(AudioObjectID objectID, UInt64 changeAction, void* changeInfo)
{
    tChanging = this;
    const OSStatus status = aspl::Device::PerformConfigurationChange(objectID, changeAction, changeInfo);
    tChanging = nullptr;
    return status;
}

// Not made: the next Resize asks again.
OSStatus LoopbackDevice::AbortConfigurationChange(AudioObjectID objectID, UInt64 changeAction, void* changeInfo)
{
    const OSStatus status = aspl::Device::AbortConfigurationChange(objectID, changeAction, changeInfo);
    Settle();
    return status;
}

void LoopbackDevice::Reshape()
{
    // Run anywhere else, the IO may still be going on with the ring and
    // the formats as they are: nothing changes, and the next Resize asks
    // again.
    if (tChanging != this) {
        return;
    }
    const uint32_t channels = wanted_.load(std::memory_order_relaxed);
    if (has_.load(std::memory_order_relaxed) == channels) {
        return;
    }
    // New streams rather than new formats for the old ones: a stream's
    // format may only be one it says it can take, and that list would have
    // to change first.
    for (const auto direction : {aspl::Direction::Input, aspl::Direction::Output}) {
        while (GetStreamCount(direction) > 0) {
            RemoveStreamAsync(GetStreamByIndex(direction, 0));
        }
    }
    // The layout and the ring first: whoever sees the new streams sees a
    // device already whole in the new size.
    SetPreferredChannelCountImpl(channels);
    ring_.Resize(channels);
    AddStreams(channels);
    has_.store(channels, std::memory_order_relaxed);
    NotifyPropertyChanged(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput);
    NotifyPropertyChanged(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput);
    NotifyPropertyChanged(kAudioDevicePropertyPreferredChannelLayout, kAudioObjectPropertyScopeInput);
    NotifyPropertyChanged(kAudioDevicePropertyPreferredChannelLayout, kAudioObjectPropertyScopeOutput);
}

void LoopbackDevice::Update(const std::string& name, bool open)
{
    bool renamed = false;
    {
        std::lock_guard<std::mutex> lock(nameMutex_);
        renamed = name_ != name;
        name_ = name;
    }
    if (renamed) {
        NotifyPropertyChanged(kAudioObjectPropertyName);
    }
    open_.store(open, std::memory_order_relaxed);
    SetCanBeDefaultDevice(open);
}

void LoopbackDevice::Hide()
{
    if (GetIsHidden()) return;
    // Off is off: from here, whoever still has it open gets silence.
    hidden_.store(true, std::memory_order_relaxed);
    SetCanBeDefaultDevice(false);
    SetIsHidden(true);
}

void LoopbackDevice::Show()
{
    if (!GetIsHidden()) return;
    SetIsHidden(false);
    hidden_.store(false, std::memory_order_relaxed);
    SetCanBeDefaultDevice(open_.load(std::memory_order_relaxed));
}

OSStatus LoopbackDevice::GetPropertyData(AudioObjectID objectID, pid_t clientPID,
    const AudioObjectPropertyAddress* address, UInt32 qualifierDataSize, const void* qualifierData, UInt32 inDataSize,
    UInt32* outDataSize, void* outData) const
{
    const OSStatus status = aspl::Device::GetPropertyData(
        objectID, clientPID, address, qualifierDataSize, qualifierData, inDataSize, outDataSize, outData);
    if (status == kAudioHardwareNoError && address && outData && objectID == GetID()
        && address->mSelector == kAudioDevicePropertyDeviceCanBeDefaultDevice
        && address->mScope == kAudioObjectPropertyScopeInput) {
        *static_cast<UInt32*>(outData) = GetIsHidden() ? 0 : 1;
    }
    return status;
}

std::string LoopbackDevice::GetName() const
{
    std::lock_guard<std::mutex> lock(nameMutex_);
    return name_;
}

OSStatus LoopbackDevice::WillDoIOOperationImpl(
    UInt32 clientID, UInt32 operationID, Boolean* outWillDo, Boolean* outWillDoInPlace)
{
    if (operationID == kAudioServerPlugInIOOperationProcessOutput) {
        *outWillDo = true;
        *outWillDoInPlace = true;
        return kAudioHardwareNoError;
    }
    return aspl::Device::WillDoIOOperationImpl(clientID, operationID, outWillDo, outWillDoInPlace);
}

// Realtime. ProcessOutput is each client's own sound, before the audio
// service mixes them: here a closed device silences everybody but Wavelane.
// A device turned off (hidden) lets nothing through, either way.
OSStatus LoopbackDevice::DoIOOperationImpl(AudioObjectID streamID, UInt32 clientID, UInt32 operationID,
    UInt32 frameCount, const AudioServerPlugInIOCycleInfo* cycle, void* main, void* secondary)
{
    if (hidden_.load(std::memory_order_relaxed)
        && (operationID == kAudioServerPlugInIOOperationProcessOutput
            || operationID == kAudioServerPlugInIOOperationReadInput)) {
        std::memset(main, 0, sizeof(Float32) * frameCount * ring_.Channels());
        if (operationID == kAudioServerPlugInIOOperationReadInput) return kAudioHardwareNoError;
    }
    if (operationID == kAudioServerPlugInIOOperationProcessOutput) {
        const auto client = std::static_pointer_cast<LoopbackClient>(GetClientByID(clientID));
        if (open_.load(std::memory_order_relaxed) || (client && client->isWavelane)) {
            if (client) client->heard.fetch_add(1, std::memory_order_relaxed);
        } else {
            std::memset(main, 0, sizeof(Float32) * frameCount * ring_.Channels());
            if (client) client->silenced.fetch_add(1, std::memory_order_relaxed);
        }
        return kAudioHardwareNoError;
    }
    return aspl::Device::DoIOOperationImpl(streamID, clientID, operationID, frameCount, cycle, main, secondary);
}

} // namespace wavelane
