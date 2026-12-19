// Wavelane's audio driver. It runs inside the audio service's helper, not in
// the app: the virtual devices are there whether or not the app is running.
//
// The app says which devices there should be by setting one property; the
// driver makes it so, and remembers it over a restart.
#include "DeviceList.hpp"
#include "LoopbackDevice.hpp"

#include <aspl/Driver.hpp>

#include <dispatch/dispatch.h>

#include <algorithm>
#include <chrono>
#include <map>
#include <memory>
#include <mutex>
#include <sstream>
#include <string>
#include <vector>

namespace wavelane {

namespace {

constexpr AudioObjectPropertySelector kVersionProperty = 'wlvr';
constexpr AudioObjectPropertySelector kListProperty = 'wlls';
constexpr AudioObjectPropertySelector kStatusProperty = 'wlst';
constexpr const char* kStorageKey = "devices";

/// How long a device that went is kept at most, and how often it is looked
/// at to see whether it can go before that.
constexpr auto kRetiredAtMost = std::chrono::seconds(5);
constexpr int64_t kPruneEvery = 250 * NSEC_PER_MSEC;

struct Retired
{
    std::shared_ptr<LoopbackDevice> device;
    std::chrono::steady_clock::time_point until;
};

class Driver : public aspl::DriverRequestHandler
{
public:
    Driver()
    {
        // The default tracer writes to the system log for every call.
        auto tracer = std::make_shared<aspl::Tracer>(aspl::Tracer::Mode::Noop);
        context_ = std::make_shared<aspl::Context>(tracer);
        aspl::PluginParameters parameters;
        parameters.Manufacturer = WL_MANUFACTURER;
        plugin_ = std::make_shared<aspl::Plugin>(context_, parameters);
        plugin_->RegisterCustomProperty(kVersionProperty, std::function<CFStringRef()>([] {
            return CFStringCreateWithCString(nullptr, kProtocolVersion, kCFStringEncodingUTF8);
        }));
        plugin_->RegisterCustomProperty(kListProperty,
            std::function<CFStringRef()>([this] {
                std::lock_guard<std::mutex> lock(mutex_);
                return CopyDeviceList(wanted_);
            }),
            std::function<void(CFStringRef)>([this](CFStringRef text) { Receive(text); }));
        plugin_->RegisterCustomProperty(kStatusProperty, std::function<CFStringRef()>([this] { return CopyStatus(); }));
        driver_ = std::make_shared<aspl::Driver>(context_, plugin_);
        driver_->SetDriverHandler(this);
    }

    AudioServerPlugInDriverRef Reference() { return driver_->GetReference(); }

    /// The audio service is up: bring back the devices of last time.
    OSStatus OnInitialize() override
    {
        const auto [text, found] = driver_->GetStorage()->ReadString(kStorageKey);
        if (!found) {
            return kAudioHardwareNoError;
        }
        std::vector<DeviceSpec> list;
        CFStringRef string = CFStringCreateWithCString(nullptr, text.c_str(), kCFStringEncodingUTF8);
        if (ParseDeviceList(string, list)) {
            {
                std::lock_guard<std::mutex> lock(mutex_);
                wanted_ = list;
            }
            dispatch_sync(queue_, ^{ Apply(); });
        }
        if (string) CFRelease(string);
        return kAudioHardwareNoError;
    }

private:
    void Receive(CFStringRef text)
    {
        std::vector<DeviceSpec> list;
        if (!ParseDeviceList(text, list)) {
            return; // not a list: everything stays as it is
        }
        bool same = false;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            same = list == wanted_;
            wanted_ = std::move(list);
        }
        // Not here: the audio service is waiting for this call to return.
        // The same list again is still made so: a change of size the audio
        // service gave up on is asked for again.
        dispatch_async(queue_, ^{
            Apply();
            if (!same) Remember();
        });
    }

    /// Only on `queue_`.
    void Apply()
    {
        std::vector<DeviceSpec> wanted;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            wanted = wanted_;
        }
        for (auto it = devices_.begin(); it != devices_.end();) {
            const bool kept = std::any_of(wanted.begin(), wanted.end(),
                [&](const DeviceSpec& spec) { return spec.uid == it->first; });
            if (kept) {
                ++it;
                continue;
            }
            Retire(it->second);
            it = devices_.erase(it);
        }
        for (const DeviceSpec& spec : wanted) {
            auto& device = devices_[spec.uid];
            if (!device) {
                device = Revive(spec.uid);
                if (!device) device = LoopbackDevice::Make(context_, spec);
                plugin_->AddDevice(device);
            }
            // Another size is the same device: the audio service stops its
            // IO for the change, and whoever uses it sees it change.
            device->Resize(spec.channels);
            device->Update(spec.name, spec.open);
        }
        Prune();
    }

    /// A device that goes may still be in use: an app may be in the middle
    /// of its IO, and the audio service may still call it. It is told that
    /// it is gone, taken out of the list, and kept until nobody uses it. A
    /// change of size still waiting is not made: its IO may still go on.
    void Retire(const std::shared_ptr<LoopbackDevice>& device)
    {
        device->SetIsAlive(false);
        plugin_->RemoveDevice(device);
        std::lock_guard<std::mutex> lock(mutex_);
        retired_.push_back({device, std::chrono::steady_clock::now() + kRetiredAtMost});
    }

    /// The same device again, if it went so recently that it is still kept.
    std::shared_ptr<LoopbackDevice> Revive(const std::string& uid)
    {
        std::shared_ptr<LoopbackDevice> device;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            const auto it = std::find_if(retired_.begin(), retired_.end(),
                [&](const Retired& retired) { return retired.device->GetDeviceUID() == uid; });
            if (it == retired_.end()) return nullptr;
            device = it->device;
            retired_.erase(it);
        }
        device->SetIsAlive(true);
        return device;
    }

    /// Lets go of the devices that went and that nobody uses any more, or
    /// that went long enough ago. Looks again a little later while any is
    /// left.
    void Prune()
    {
        bool left = false;
        std::vector<Retired> gone; // let go of outside the lock
        {
            std::lock_guard<std::mutex> lock(mutex_);
            const auto now = std::chrono::steady_clock::now();
            const auto keep = std::stable_partition(retired_.begin(), retired_.end(), [&](const Retired& retired) {
                const bool unused = retired.device->GetClients().empty() && !retired.device->GetIsRunning();
                return !unused && now < retired.until;
            });
            gone.assign(keep, retired_.end());
            retired_.erase(keep, retired_.end());
            left = !retired_.empty();
        }
        if (left && !pruneScheduled_) {
            pruneScheduled_ = true;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kPruneEvery), queue_, ^{
                pruneScheduled_ = false;
                Prune();
            });
        }
    }

    void Remember()
    {
        std::string text;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            CFStringRef string = CopyDeviceList(wanted_);
            text = FromCFString(string);
            CFRelease(string);
        }
        driver_->GetStorage()->WriteString(kStorageKey, text);
    }

    /// Who has each device open, and whether they are let in. For finding
    /// out what is wrong on a Mac where something is.
    CFStringRef CopyStatus()
    {
        std::ostringstream text;
        for (UInt32 index = 0; index < plugin_->GetDeviceCount(); ++index) {
            const auto device = plugin_->GetDeviceByIndex(index);
            if (!device) continue;
            text << device->GetDeviceUID() << " running=" << device->GetIsRunning() << "\n";
            for (const auto& client : device->GetClients()) {
                const auto mine = std::static_pointer_cast<LoopbackClient>(client);
                text << "  " << mine->GetBundleID() << " pid=" << mine->GetProcessID()
                     << " heard=" << mine->heard.load() << " silenced=" << mine->silenced.load() << "\n";
            }
        }
        std::lock_guard<std::mutex> lock(mutex_);
        for (const auto& retired : retired_) {
            text << retired.device->GetDeviceUID() << " retired running=" << retired.device->GetIsRunning()
                 << " clients=" << retired.device->GetClients().size() << "\n";
        }
        return CFStringCreateWithCString(nullptr, text.str().c_str(), kCFStringEncodingUTF8);
    }

    std::shared_ptr<aspl::Context> context_;
    std::shared_ptr<aspl::Plugin> plugin_;
    std::shared_ptr<aspl::Driver> driver_;
    dispatch_queue_t queue_ = dispatch_queue_create(WL_DEVICE_UID_PREFIX "queue", DISPATCH_QUEUE_SERIAL);
    std::map<std::string, std::shared_ptr<LoopbackDevice>> devices_; // only on `queue_`
    bool pruneScheduled_ = false; // only on `queue_`
    std::mutex mutex_;
    std::vector<DeviceSpec> wanted_; // guarded by `mutex_`
    std::vector<Retired> retired_; // guarded by `mutex_`
};

} // namespace

} // namespace wavelane

extern "C" __attribute__((visibility("default"))) void* WavelaneDriverEntryPoint(CFAllocatorRef, CFUUIDRef type)
{
    if (!type || !CFEqual(type, kAudioServerPlugInTypeUUID)) {
        return nullptr;
    }
    // Never torn down: it lives as long as the process that loaded it.
    static auto* driver = new wavelane::Driver();
    return driver->Reference();
}
