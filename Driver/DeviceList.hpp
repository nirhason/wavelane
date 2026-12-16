// Which virtual devices there should be, as the app hands it over and as it
// is kept between restarts: an XML property list in a string.
#pragma once

#include <CoreFoundation/CoreFoundation.h>

#include <cstdint>
#include <string>
#include <vector>

namespace wavelane {

/// Raised when the app and the driver would no longer understand each other.
constexpr const char* kProtocolVersion = "1";

constexpr uint32_t kMaxChannels = 64;
constexpr size_t kMaxDevices = 16;
constexpr size_t kMaxNameLength = 128; // characters

struct DeviceSpec
{
    std::string uid;
    std::string name;
    uint32_t channels = 2;
    /// Whether apps other than Wavelane may play into it. A convenience, so
    /// that no app ends up in a recording by mistake, and not a lock: any
    /// program of this user can set the list, or say it is Wavelane.
    bool open = false;

    bool operator==(const DeviceSpec& other) const
    {
        return uid == other.uid && name == other.name && channels == other.channels && open == other.open;
    }
};

/// Anybody on this Mac may set the property, so nothing in it is trusted:
/// what is not a device of ours is left out and what is out of range is
/// brought back. False when it is no list at all.
bool ParseDeviceList(CFStringRef text, std::vector<DeviceSpec>& out);

/// The caller releases the string.
CFStringRef CopyDeviceList(const std::vector<DeviceSpec>& list);

std::string FromCFString(CFStringRef text);

} // namespace wavelane
