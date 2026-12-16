#include "DeviceList.hpp"

#include <algorithm>
#include <cstring>

namespace wavelane {

namespace {

template <typename T>
class Ref
{
public:
    explicit Ref(T value) : value_(value) {}
    ~Ref() { if (value_) CFRelease(value_); }
    Ref(const Ref&) = delete;
    Ref& operator=(const Ref&) = delete;
    T get() const { return value_; }
    explicit operator bool() const { return value_ != nullptr; }

private:
    T value_;
};

CFStringRef StringValue(CFDictionaryRef entry, CFStringRef key)
{
    CFTypeRef value = CFDictionaryGetValue(entry, key);
    return value && CFGetTypeID(value) == CFStringGetTypeID() ? static_cast<CFStringRef>(value) : nullptr;
}

} // namespace

std::string FromCFString(CFStringRef text)
{
    if (!text) {
        return {};
    }
    const CFIndex size = CFStringGetMaximumSizeForEncoding(CFStringGetLength(text), kCFStringEncodingUTF8) + 1;
    std::string buffer(static_cast<size_t>(size), '\0');
    if (!CFStringGetCString(text, buffer.data(), size, kCFStringEncodingUTF8)) {
        return {};
    }
    buffer.resize(strlen(buffer.c_str()));
    return buffer;
}

bool ParseDeviceList(CFStringRef text, std::vector<DeviceSpec>& out)
{
    if (!text) {
        return false;
    }
    Ref<CFDataRef> data(CFStringCreateExternalRepresentation(nullptr, text, kCFStringEncodingUTF8, 0));
    if (!data) {
        return false;
    }
    Ref<CFPropertyListRef> root(
        CFPropertyListCreateWithData(nullptr, data.get(), kCFPropertyListImmutable, nullptr, nullptr));
    if (!root || CFGetTypeID(root.get()) != CFArrayGetTypeID()) {
        return false;
    }
    const auto array = static_cast<CFArrayRef>(root.get());
    std::vector<DeviceSpec> result;
    for (CFIndex index = 0; index < CFArrayGetCount(array) && result.size() < kMaxDevices; ++index) {
        CFTypeRef item = CFArrayGetValueAtIndex(array, index);
        if (CFGetTypeID(item) != CFDictionaryGetTypeID()) {
            continue;
        }
        const auto entry = static_cast<CFDictionaryRef>(item);
        DeviceSpec spec;
        spec.uid = FromCFString(StringValue(entry, CFSTR("uid")));
        const std::string prefix = WL_DEVICE_UID_PREFIX;
        if (spec.uid.size() <= prefix.size() || spec.uid.size() > 200 || spec.uid.compare(0, prefix.size(), prefix) != 0
            || std::any_of(result.begin(), result.end(), [&](const DeviceSpec& other) { return other.uid == spec.uid; })) {
            continue;
        }
        if (CFStringRef name = StringValue(entry, CFSTR("name"))) {
            const CFIndex length = std::min<CFIndex>(CFStringGetLength(name), kMaxNameLength);
            Ref<CFStringRef> shortened(CFStringCreateWithSubstring(nullptr, name, CFRangeMake(0, length)));
            spec.name = FromCFString(shortened.get());
        }
        if (spec.name.empty()) {
            spec.name = "Virtual Device";
        }
        CFTypeRef channels = CFDictionaryGetValue(entry, CFSTR("channels"));
        SInt64 count = 2;
        if (channels && CFGetTypeID(channels) == CFNumberGetTypeID()) {
            CFNumberGetValue(static_cast<CFNumberRef>(channels), kCFNumberSInt64Type, &count);
        }
        spec.channels = static_cast<uint32_t>(std::clamp<SInt64>(count, 1, kMaxChannels));
        CFTypeRef open = CFDictionaryGetValue(entry, CFSTR("open"));
        spec.open = open && CFGetTypeID(open) == CFBooleanGetTypeID() && CFBooleanGetValue(static_cast<CFBooleanRef>(open));
        result.push_back(std::move(spec));
    }
    out = std::move(result);
    return true;
}

CFStringRef CopyDeviceList(const std::vector<DeviceSpec>& list)
{
    Ref<CFMutableArrayRef> array(CFArrayCreateMutable(nullptr, 0, &kCFTypeArrayCallBacks));
    for (const DeviceSpec& spec : list) {
        Ref<CFMutableDictionaryRef> entry(CFDictionaryCreateMutable(
            nullptr, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks));
        Ref<CFStringRef> uid(CFStringCreateWithCString(nullptr, spec.uid.c_str(), kCFStringEncodingUTF8));
        Ref<CFStringRef> name(CFStringCreateWithCString(nullptr, spec.name.c_str(), kCFStringEncodingUTF8));
        const SInt64 count = spec.channels;
        Ref<CFNumberRef> channels(CFNumberCreate(nullptr, kCFNumberSInt64Type, &count));
        if (!uid || !name || !channels) {
            continue;
        }
        CFDictionarySetValue(entry.get(), CFSTR("uid"), uid.get());
        CFDictionarySetValue(entry.get(), CFSTR("name"), name.get());
        CFDictionarySetValue(entry.get(), CFSTR("channels"), channels.get());
        CFDictionarySetValue(entry.get(), CFSTR("open"), spec.open ? kCFBooleanTrue : kCFBooleanFalse);
        CFArrayAppendValue(array.get(), entry.get());
    }
    Ref<CFDataRef> data(
        CFPropertyListCreateData(nullptr, array.get(), kCFPropertyListXMLFormat_v1_0, 0, nullptr));
    CFStringRef text = data ? CFStringCreateFromExternalRepresentation(nullptr, data.get(), kCFStringEncodingUTF8) : nullptr;
    return text ? text : CFSTR("");
}

} // namespace wavelane
