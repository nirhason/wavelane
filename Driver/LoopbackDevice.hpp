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

    std::string GetName() const override;

    LoopbackRing& Ring() { return ring_; }

    /// Anybody may record from it: as a microphone it can always be the
    /// Mac's default, and as a speaker only while it is open.
    OSStatus GetPropertyData(AudioObjectID objectID, pid_t clientPID, const AudioObjectPropertyAddress* address,
        UInt32 qualifierDataSize, const void* qualifierData, UInt32 inDataSize, UInt32* outDataSize,
        void* outData) const override;

protected:
    OSStatus WillDoIOOperationImpl(UInt32 clientID, UInt32 operationID,
        Boolean* outWillDo, Boolean* outWillDoInPlace) override;

    OSStatus DoIOOperationImpl(AudioObjectID streamID, UInt32 clientID, UInt32 operationID, UInt32 frameCount,
        const AudioServerPlugInIOCycleInfo* cycle, void* main, void* secondary) override;

private:
    static aspl::DeviceParameters Parameters(const DeviceSpec& spec);

    LoopbackRing ring_;
    std::atomic<bool> open_;
    mutable std::mutex nameMutex_;
    std::string name_;
};

} // namespace wavelane
