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
#include <map>
#include <memory>
#include <mutex>
#include <sstream>
#include <string>
#include <unistd.h>
#include <vector>

namespace wavelane {

namespace {

constexpr AudioObjectPropertySelector kVersionProperty = 'wlvr';
constexpr AudioObjectPropertySelector kListProperty = 'wlls';
constexpr AudioObjectPropertySelector kStatusProperty = 'wlst';
constexpr const char* kStorageKey = "devices";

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
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (list == wanted_) return;
            wanted_ = std::move(list);
        }
        // Not here: the audio service is waiting for this call to return.
        dispatch_async(queue_, ^{ Apply(); Remember(); });
    }

    /// Only on `queue_`.
    void Apply()
    {
        std::vector<DeviceSpec> wanted;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            wanted = wanted_;
        }
        bool replacing = false;
        for (auto it = devices_.begin(); it != devices_.end();) {
            const auto spec = std::find_if(wanted.begin(), wanted.end(),
                [&](const DeviceSpec& candidate) { return candidate.uid == it->first; });
            const bool resized = spec != wanted.end() && spec->channels != it->second->Ring().Channels();
            if (spec != wanted.end() && !resized) {
                it->second->Update(spec->name, spec->open);
                ++it;
                continue;
            }
            replacing = replacing || resized;
            plugin_->RemoveDevice(it->second);
            it = devices_.erase(it);
        }
        // A device that comes back in another size has the same UID: give
        // everybody the time to see that the old one went.
        if (replacing) {
            usleep(200000);
        }
        for (const DeviceSpec& spec : wanted) {
            if (devices_.count(spec.uid) == 0) {
                auto device = LoopbackDevice::Make(context_, spec);
                devices_[spec.uid] = device;
                plugin_->AddDevice(device);
            }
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
        return CFStringCreateWithCString(nullptr, text.str().c_str(), kCFStringEncodingUTF8);
    }

    std::shared_ptr<aspl::Context> context_;
    std::shared_ptr<aspl::Plugin> plugin_;
    std::shared_ptr<aspl::Driver> driver_;
    dispatch_queue_t queue_ = dispatch_queue_create(WL_DEVICE_UID_PREFIX "queue", DISPATCH_QUEUE_SERIAL);
    std::map<std::string, std::shared_ptr<LoopbackDevice>> devices_; // only on `queue_`
    std::mutex mutex_;
    std::vector<DeviceSpec> wanted_; // guarded by `mutex_`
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
