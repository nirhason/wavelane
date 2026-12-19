// One virtual device: whatever is played to it can be recorded from it.
#pragma once

#include "DeviceList.hpp"
#include "LoopbackRing.hpp"

#include <aspl/Device.hpp>

#include <atomic>
#include <memory>
#include <mutex>
#include <string>

namespace wavelane {

/// An app that has the device open. Whether it is Wavelane is worked out
/// here, once, so that the audio path does not compare strings.
class LoopbackClient : public aspl::Client
{
public:
    explicit LoopbackClient(const aspl::ClientInfo& info)
        : aspl::Client(info)
        , isWavelane(info.BundleID == WL_APP_BUNDLE_ID)
    {
    }

    const bool isWavelane;
    /// Cycles in which its sound was let in, and kept out.
    std::atomic<uint64_t> heard{0};
    std::atomic<uint64_t> silenced{0};
};

class LoopbackDevice : public aspl::Device
{
public:
    static constexpr uint32_t kSampleRate = 48000;

    static std::shared_ptr<LoopbackDevice> Make(std::shared_ptr<const aspl::Context> context, const DeviceSpec& spec);

    LoopbackDevice(std::shared_ptr<const aspl::Context> context, const DeviceSpec& spec);

    /// The parts that change while the device is in use.
    void Update(const std::string& name, bool open);

    /// Out of the user's sight, and no longer a default: what the device is
    /// once it is no longer wanted, instead of being taken out of the audio
    /// service. Whoever is in the middle of using it can go on.
    void Hide();
    /// Wanted again: in sight, and a default as its door says.
    void Show();

    /// Another number of channels, for the same device. The audio service is
    /// asked first, stops the device's IO, and only then lets it change: so
    /// it happens some time after this returns. Only while the device is in
    /// the audio service's list; asked again, it asks again if need be.
    void Resize(uint32_t channels);

    std::string GetName() const override;

    LoopbackRing& Ring() { return ring_; }

    /// Anybody may record from it: as a microphone it can always be the
    /// Mac's default, and as a speaker only while it is open.
    OSStatus GetPropertyData(AudioObjectID objectID, pid_t clientPID, const AudioObjectPropertyAddress* address,
        UInt32 qualifierDataSize, const void* qualifierData, UInt32 inDataSize, UInt32* outDataSize,
        void* outData) const override;

    /// The audio service has stopped the device's IO for a change asked for,
    /// or says it will not make it.
    OSStatus PerformConfigurationChange(AudioObjectID objectID, UInt64 changeAction, void* changeInfo) override;
    OSStatus AbortConfigurationChange(AudioObjectID objectID, UInt64 changeAction, void* changeInfo) override;

protected:
    OSStatus WillDoIOOperationImpl(UInt32 clientID, UInt32 operationID,
        Boolean* outWillDo, Boolean* outWillDoInPlace) override;

    OSStatus DoIOOperationImpl(AudioObjectID streamID, UInt32 clientID, UInt32 operationID, UInt32 frameCount,
        const AudioServerPlugInIOCycleInfo* cycle, void* main, void* secondary) override;

private:
    static aspl::DeviceParameters Parameters(const DeviceSpec& spec);

    void AddStreams(uint32_t channels);
    /// A change asked for is over, made or not.
    void Settle();
    /// Only while the audio service has stopped IO for it.
    void Reshape();

    LoopbackRing ring_;
    /// The number of channels it should have, and the number it has: the
    /// second changes only when the audio service lets it.
    std::atomic<uint32_t> wanted_;
    std::atomic<uint32_t> has_;
    /// Changes asked for and not yet made or given up.
    std::atomic<uint32_t> asked_{0};
    std::atomic<bool> open_;
    std::atomic<bool> hidden_{false}; // read on the realtime thread
    mutable std::mutex nameMutex_;
    std::string name_;
};

} // namespace wavelane
