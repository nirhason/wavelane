// Throwaway spike: a libASPL loopback device (output -> ring -> input) plus a
// custom plug-in property that adds/removes a second device at runtime.
// Answers: does libASPL build and load on macOS 27, and can devices come and
// go without restarting coreaudiod?
#include <aspl/Driver.hpp>

#include <CoreAudio/AudioServerPlugIn.h>
#include <dispatch/dispatch.h>

#include <atomic>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

namespace {

constexpr UInt32 kSampleRate = 48000;
constexpr UInt32 kChannels = 2;
constexpr UInt64 kRingFrames = 65536; // power of two
constexpr AudioObjectPropertySelector kControlSelector = 'scdv';

AudioStreamBasicDescription FloatFormat()
{
    AudioStreamBasicDescription format = {};
    format.mSampleRate = kSampleRate;
    format.mFormatID = kAudioFormatLinearPCM;
    format.mFormatFlags =
        kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    format.mBitsPerChannel = 32;
    format.mChannelsPerFrame = kChannels;
    format.mBytesPerFrame = sizeof(Float32) * kChannels;
    format.mFramesPerPacket = 1;
    format.mBytesPerPacket = format.mBytesPerFrame;
    return format;
}

// Realtime handler: no locks, no allocation.
class LoopbackHandler : public aspl::IORequestHandler
{
public:
    LoopbackHandler()
        : ring_(kRingFrames * kChannels, 0.0f)
    {
    }

    void OnWriteMixedOutput(const std::shared_ptr<aspl::Stream>&,
        Float64,
        Float64 timestamp,
        const void* bytes,
        UInt32 bytesCount) override
    {
        const auto* in = static_cast<const Float32*>(bytes);
        const UInt64 frames = bytesCount / (sizeof(Float32) * kChannels);
        const UInt64 start = static_cast<UInt64>(timestamp);
        for (UInt64 n = 0; n < frames; n++) {
            const UInt64 slot = ((start + n) & (kRingFrames - 1)) * kChannels;
            for (UInt32 c = 0; c < kChannels; c++) {
                ring_[slot + c] = in[n * kChannels + c];
            }
        }
        writtenEnd_.store(start + frames, std::memory_order_release);
    }

    void OnReadClientInput(const std::shared_ptr<aspl::Client>&,
        const std::shared_ptr<aspl::Stream>&,
        Float64,
        Float64 timestamp,
        void* bytes,
        UInt32 bytesCount) override
    {
        auto* out = static_cast<Float32*>(bytes);
        const UInt64 frames = bytesCount / (sizeof(Float32) * kChannels);
        const UInt64 start = static_cast<UInt64>(timestamp);
        const UInt64 end = writtenEnd_.load(std::memory_order_acquire);
        for (UInt64 n = 0; n < frames; n++) {
            const UInt64 t = start + n;
            // Silence for anything never written or already overwritten.
            const bool valid = t < end && end - t <= kRingFrames;
            const UInt64 slot = (t & (kRingFrames - 1)) * kChannels;
            for (UInt32 c = 0; c < kChannels; c++) {
                out[n * kChannels + c] = valid ? ring_[slot + c] : 0.0f;
            }
        }
    }

private:
    std::vector<Float32> ring_;
    std::atomic<UInt64> writtenEnd_{0};
};

std::shared_ptr<aspl::Device> MakeLoopbackDevice(const std::shared_ptr<aspl::Context>& context,
    const std::string& name,
    const std::string& uid)
{
    aspl::DeviceParameters params;
    params.Name = name;
    params.Manufacturer = "SoundControl spike";
    params.DeviceUID = uid;
    params.ModelUID = "sc-spike-loopback";
    params.SampleRate = kSampleRate;
    params.ChannelCount = kChannels;
    params.CanBeDefault = false;
    params.CanBeDefaultForSystemSounds = false;
    params.ClockDomain = 0x5343;

    auto device = std::make_shared<aspl::Device>(context, params);

    aspl::StreamParameters input;
    input.Direction = aspl::Direction::Input;
    input.Format = FloatFormat();
    device->AddStreamWithControlsAsync(input);

    aspl::StreamParameters output;
    output.Direction = aspl::Direction::Output;
    output.Format = FloatFormat();
    device->AddStreamWithControlsAsync(output);

    device->SetIOHandler(std::make_shared<LoopbackHandler>());
    return device;
}

struct Spike
{
    std::shared_ptr<aspl::Context> context = std::make_shared<aspl::Context>();
    std::shared_ptr<aspl::Plugin> plugin;
    std::shared_ptr<aspl::Driver> driver;
    std::mutex mutex;
    std::shared_ptr<aspl::Device> dynamicDevice;
    std::string lastCommand = "none";

    Spike()
    {
        aspl::PluginParameters pluginParams;
        pluginParams.Manufacturer = "SoundControl spike";
        plugin = std::make_shared<aspl::Plugin>(context, pluginParams);
        plugin->AddDevice(MakeLoopbackDevice(context, "SC Spike Loopback", "sc-spike-loopback-1"));

        // Control channel: the app sets a string, the plug-in reacts off-thread.
        plugin->RegisterCustomProperty(
            kControlSelector,
            std::function<CFStringRef()>([this]() -> CFStringRef {
                std::lock_guard<std::mutex> lock(mutex);
                return CFStringCreateWithCString(
                    kCFAllocatorDefault, lastCommand.c_str(), kCFStringEncodingUTF8);
            }),
            std::function<void(CFStringRef)>([this](CFStringRef value) {
                char buffer[256] = {};
                if (!value ||
                    !CFStringGetCString(value, buffer, sizeof(buffer), kCFStringEncodingUTF8)) {
                    return;
                }
                const std::string command = buffer;
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                    Apply(command);
                });
            }));

        driver = std::make_shared<aspl::Driver>(context, plugin);
    }

    void Apply(const std::string& command)
    {
        std::lock_guard<std::mutex> lock(mutex);
        lastCommand = command;
        if (command.rfind("add:", 0) == 0 && !dynamicDevice) {
            dynamicDevice =
                MakeLoopbackDevice(context, command.substr(4), "sc-spike-loopback-dynamic");
            plugin->AddDevice(dynamicDevice);
        } else if (command == "remove" && dynamicDevice) {
            plugin->RemoveDevice(dynamicDevice);
            dynamicDevice.reset();
        }
    }
};

} // namespace

extern "C" void* SCSpikeDriverEntryPoint(CFAllocatorRef, CFUUIDRef typeUUID)
{
    if (!CFEqual(typeUUID, kAudioServerPlugInTypeUUID)) {
        return nullptr;
    }
    static Spike* spike = new Spike();
    return spike->driver->GetReference();
}
