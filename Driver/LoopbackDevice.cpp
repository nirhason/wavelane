#include "LoopbackDevice.hpp"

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
    , open_(spec.open)
    , name_(spec.name)
{
}

std::shared_ptr<LoopbackDevice> LoopbackDevice::Make(
    std::shared_ptr<const aspl::Context> context, const DeviceSpec& spec)
{
    auto device = std::make_shared<LoopbackDevice>(std::move(context), spec);
    // No volume or mute of its own: what goes in is what comes out.
    for (const auto direction : {aspl::Direction::Input, aspl::Direction::Output}) {
        aspl::StreamParameters stream;
        stream.Direction = direction;
        stream.Format = Format(spec.channels);
        device->AddStreamAsync(stream);
    }
    device->SetControlHandler(std::make_shared<Control>(device->ring_));
    device->SetIOHandler(std::make_shared<Transfer>(device->ring_));
    return device;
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

OSStatus LoopbackDevice::GetPropertyData(AudioObjectID objectID, pid_t clientPID,
    const AudioObjectPropertyAddress* address, UInt32 qualifierDataSize, const void* qualifierData, UInt32 inDataSize,
    UInt32* outDataSize, void* outData) const
{
    const OSStatus status = aspl::Device::GetPropertyData(
        objectID, clientPID, address, qualifierDataSize, qualifierData, inDataSize, outDataSize, outData);
    if (status == kAudioHardwareNoError && address && outData && objectID == GetID()
        && address->mSelector == kAudioDevicePropertyDeviceCanBeDefaultDevice
        && address->mScope == kAudioObjectPropertyScopeInput) {
        *static_cast<UInt32*>(outData) = 1;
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
OSStatus LoopbackDevice::DoIOOperationImpl(AudioObjectID streamID, UInt32 clientID, UInt32 operationID,
    UInt32 frameCount, const AudioServerPlugInIOCycleInfo* cycle, void* main, void* secondary)
{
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
