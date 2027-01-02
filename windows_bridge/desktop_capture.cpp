// Captures a Windows desktop monitor and relays basic input to windows on it.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include "virtual_monitors.h"
#include <setupapi.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <cwctype>
#include <set>
#include <string>
#include <vector>

namespace {
namespace fs = std::filesystem;
using Clock = std::chrono::steady_clock;

struct Monitor {
    std::wstring name;
    RECT area;
};

BOOL CALLBACK addMonitor(HMONITOR handle, HDC, LPRECT, LPARAM context) {
    MONITORINFOEXW info{};
    info.cbSize = sizeof(info);
    if (GetMonitorInfoW(handle, &info)) {
        reinterpret_cast<std::vector<Monitor> *>(context)->push_back({info.szDevice, info.rcMonitor});
    }
    return TRUE;
}

std::vector<Monitor> monitors() {
    std::vector<Monitor> result;
    EnumDisplayMonitors(nullptr, nullptr, addMonitor, reinterpret_cast<LPARAM>(&result));
    return result;
}

std::string displayId(const std::wstring &device) {
    // Win32 monitor device names end in DISPLAYn. The escaped device path is not needed in the IPC.
    const auto tail = device.find_last_of(L'\\');
    const auto id = device.substr(tail == std::wstring::npos ? 0 : tail + 1);
    return std::string(id.begin(), id.end());
}

std::set<std::wstring> virtualDisplays() {
    std::set<std::wstring> virtualSources, physicalSources;
    UINT32 pathsCount = 0, modesCount = 0;
    for (int attempt = 0; attempt < 3; ++attempt) {
        if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &pathsCount, &modesCount) != ERROR_SUCCESS) break;
        std::vector<DISPLAYCONFIG_PATH_INFO> paths(pathsCount);
        std::vector<DISPLAYCONFIG_MODE_INFO> modes(modesCount);
        const auto result = QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &pathsCount, paths.data(),
                                               &modesCount, modes.data(), nullptr);
        if (result == ERROR_INSUFFICIENT_BUFFER) continue;
        if (result != ERROR_SUCCESS) break;
        paths.resize(pathsCount);
        for (const auto &path : paths) {
            DISPLAYCONFIG_SOURCE_DEVICE_NAME source{};
            source.header = {DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME, sizeof(source),
                             path.sourceInfo.adapterId, path.sourceInfo.id};
            if (DisplayConfigGetDeviceInfo(&source.header) != ERROR_SUCCESS) continue;
            if (path.targetInfo.outputTechnology == DISPLAYCONFIG_OUTPUT_TECHNOLOGY_INDIRECT_VIRTUAL
                || virtual_monitors::isMttAdapter(path.targetInfo.adapterId)) {
                virtualSources.insert(source.viewGdiDeviceName);
            } else {
                physicalSources.insert(source.viewGdiDeviceName);
            }
        }
        break;
    }
    // A mirrored source can still drive a physical display.
    for (const auto &source : physicalSources) virtualSources.erase(source);
    return virtualSources;
}

bool isKnownVirtualAdapter(const std::wstring &name) {
    DISPLAY_DEVICEW device{};
    device.cb = sizeof(device);
    if (!EnumDisplayDevicesW(name.c_str(), 0, &device, 0)) return false;
    std::wstring label = device.DeviceString;
    std::transform(label.begin(), label.end(), label.begin(), [](wchar_t character) {
        return static_cast<wchar_t>(std::towlower(character));
    });
    return label.find(L"virtual display") != std::wstring::npos
        || label.find(L"virtual monitor") != std::wstring::npos
        || label.find(L"mtt vdd") != std::wstring::npos;
}

std::string monitorKey(const std::wstring &name) {
    DISPLAY_DEVICEW device{};
    device.cb = sizeof(device);
    if (!EnumDisplayDevicesW(name.c_str(), 0, &device, EDD_GET_DEVICE_INTERFACE_NAME)) return {};
    std::string key;
    for (wchar_t character : std::wstring(device.DeviceID)) {
        key += std::to_string(static_cast<unsigned>(character)) + '.';
    }
    return key;
}

int list() {
    const auto virtualSources = virtualDisplays();
    bool first = true;
    std::cout << '[';
    for (const auto &monitor : monitors()) {
        const auto &r = monitor.area;
        std::cout << (first ? "" : ",") << "{\"id\":\"" << displayId(monitor.name) << "\",\"x\":"
                  << r.left << ",\"y\":" << r.top << ",\"width\":" << r.right - r.left
                  << ",\"height\":" << r.bottom - r.top
                  << ",\"key\":\"" << monitorKey(monitor.name) << "\""
                  << ",\"virtual\":" << (virtualSources.count(monitor.name) || isKnownVirtualAdapter(monitor.name)
                      ? "true" : "false") << '}';
        first = false;
    }
    std::cout << "]\n";
    return 0;
}

struct Frame {
    HDC screen = GetDC(nullptr);
    HDC canvas = screen ? CreateCompatibleDC(screen) : nullptr;
    HBITMAP bitmap = nullptr;
    HGDIOBJ previous = nullptr;
    unsigned char *pixels = nullptr;
    unsigned width = 0, height = 0;
    std::vector<unsigned char> lastFrame;
    SIZE lastSource{};

    ~Frame() {
        clear();
        if (canvas) DeleteDC(canvas);
        if (screen) ReleaseDC(nullptr, screen);
    }

    void clear() {
        if (!bitmap) return;
        SelectObject(canvas, previous);
        DeleteObject(bitmap);
        bitmap = nullptr;
        lastFrame.clear();
    }

    bool allocate(unsigned w, unsigned h) {
        if (bitmap && w == width && h == height) return true;
        clear();
        if (!canvas) return false;
        BITMAPINFO info{};
        info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
        info.bmiHeader.biWidth = static_cast<LONG>(w);
        info.bmiHeader.biHeight = -static_cast<LONG>(h);
        info.bmiHeader.biPlanes = 1;
        info.bmiHeader.biBitCount = 32;
        void *buffer = nullptr;
        bitmap = CreateDIBSection(screen, &info, DIB_RGB_COLORS, &buffer, nullptr, 0);
        if (!bitmap) return false;
        previous = SelectObject(canvas, bitmap);
        pixels = static_cast<unsigned char *>(buffer);
        width = w;
        height = h;
        return true;
    }

    bool write(const RECT &area, unsigned sequence, const fs::path &file) {
        const LONG sw = area.right - area.left, sh = area.bottom - area.top;
        if (!StretchBlt(canvas, 0, 0, width, height, screen, area.left, area.top, sw, sh,
                        SRCCOPY | CAPTUREBLT)) return false;
        GdiFlush();
        const size_t length = size_t(width) * height * 4;
        for (size_t offset = 0; offset < length; offset += 4) {
            std::swap(pixels[offset], pixels[offset + 2]);
            pixels[offset + 3] = 255;
        }
        if (lastSource.cx == sw && lastSource.cy == sh && lastFrame.size() == length
            && std::memcmp(lastFrame.data(), pixels, length) == 0) return true;
        const auto pending = file.wstring() + L".tmp";
        auto *output = _wfopen(pending.c_str(), L"wb");
        if (!output) return false;
        const unsigned header[] = {sequence, width, height, static_cast<unsigned>(sw), static_cast<unsigned>(sh)};
        const auto ok = std::fwrite(header, sizeof(header), 1, output) == 1
            && std::fwrite(pixels, 1, length, output) == length;
        const auto closed = std::fclose(output) == 0;
        if (ok && closed && MoveFileExW(pending.c_str(), file.c_str(), MOVEFILE_REPLACE_EXISTING)) {
            lastFrame.assign(pixels, pixels + length);
            lastSource = {sw, sh};
            return true;
        }
        DeleteFileW(pending.c_str());
        return false;
    }
};

struct PanelInput {
    HWND keyboard = nullptr;
    HWND dragging = nullptr;
    WPARAM buttons = 0;

    void pointer(const RECT &area, long x, long y, unsigned button, bool down) {
        POINT point{area.left + x, area.top + y};
        if (!PtInRect(&area, point)) return;
        HWND window = dragging ? dragging : WindowFromPoint(point);
        if (!window) return;

        POINT client = point;
        if (!ScreenToClient(window, &client)) return;
        const LPARAM local = MAKELPARAM(client.x, client.y);
        if (button == 0) {
            PostMessageW(window, WM_MOUSEMOVE, buttons, local);
        } else if (button <= 3) {
            static constexpr WPARAM masks[] = {MK_LBUTTON, MK_RBUTTON, MK_MBUTTON};
            static constexpr UINT press[] = {WM_LBUTTONDOWN, WM_RBUTTONDOWN, WM_MBUTTONDOWN};
            static constexpr UINT release[] = {WM_LBUTTONUP, WM_RBUTTONUP, WM_MBUTTONUP};
            const auto i = button - 1;
            if (down) {
                dragging = window;
                keyboard = window;
                buttons |= masks[i];
            } else {
                buttons &= ~masks[i];
                if (!buttons) dragging = nullptr;
            }
            PostMessageW(window, down ? press[i] : release[i], buttons, local);
        } else if ((button == 4 || button == 5) && down) {
            PostMessageW(window, WM_MOUSEWHEEL, MAKEWPARAM(buttons, button == 4 ? WHEEL_DELTA : -WHEEL_DELTA),
                         MAKELPARAM(point.x, point.y));
        }
    }

    void key(unsigned value, bool text) const {
        if (!IsWindow(keyboard)) return;
        if (text) {
            if (value >= 0x10000 && value <= 0x10ffff) {
                value -= 0x10000;
                PostMessageW(keyboard, WM_CHAR, 0xd800 + (value >> 10), 1);
                PostMessageW(keyboard, WM_CHAR, 0xdc00 + (value & 0x3ff), 1);
            } else if (value >= 32 && value <= 0xffff) {
                PostMessageW(keyboard, WM_CHAR, value, 1);
            }
        } else if (value > 0 && value <= 0xff) {
            const auto scan = MapVirtualKeyW(value, MAPVK_VK_TO_VSC);
            // The app's own TranslateMessage call adds WM_CHAR for Enter, Backspace and Tab.
            PostMessageW(keyboard, WM_KEYDOWN, value, 1 | (scan << 16));
            PostMessageW(keyboard, WM_KEYUP, value, static_cast<LPARAM>(0xc0000001u | (scan << 16)));
        }
    }

    void consume(const fs::path &directory, const RECT &area, unsigned &maxWidth, unsigned &maxHeight) {
        std::error_code error;
        std::vector<fs::path> commands;
        for (const auto &entry : fs::directory_iterator(directory, error)) {
            if (entry.path().extension() == L".request") commands.push_back(entry.path());
        }
        std::sort(commands.begin(), commands.end());
        bool translating = false;
        for (const auto &command : commands) {
            std::ifstream stream(command);
            std::string action;
            stream >> action;
            if (action == "pointer") {
                long x, y;
                unsigned button, down;
                if (stream >> x >> y >> button >> down) pointer(area, x, y, button, down != 0);
            } else if (action == "resolution") {
                unsigned width, height;
                if (stream >> width >> height && width >= 320 && width <= 3840
                    && height >= 200 && height <= 2160) {
                    maxWidth = width;
                    maxHeight = height;
                }
            } else if (action == "key") {
                unsigned value, text;
                if (stream >> value >> text) {
                    // The app queues the character of a key such as Enter behind everything that is already
                    // there. Text that follows it waits for the next round, or it would come first.
                    if (text && translating) break;
                    translating = translating || !text;
                    key(value, text != 0);
                }
            }
            stream.close();
            fs::remove(command, error);
        }
    }
};

struct MonitorLock {
    HANDLE mutex = CreateMutexW(nullptr, FALSE, L"Local\\RayLiminalVirtualMonitorTopology");
    DWORD result = mutex ? WaitForSingleObject(mutex, 5000) : WAIT_FAILED;
    bool acquired() const { return result == WAIT_OBJECT_0 || result == WAIT_ABANDONED; }
    ~MonitorLock() {
        if (acquired()) ReleaseMutex(mutex);
        if (mutex) CloseHandle(mutex);
    }
};

bool writeMessage(const fs::path &directory, const std::string &text, const std::wstring &name = L"result") {
    const auto pending = directory / (name + L".tmp");
    std::ofstream file(pending);
    file << text;
    file.close();
    return file.good() && MoveFileExW(pending.c_str(), (directory / name).c_str(), MOVEFILE_REPLACE_EXISTING);
}

void checkModeRequest(const fs::path &directory, const DISPLAYCONFIG_PATH_INFO &owned) {
    const auto path = directory / L"mode.request";
    std::ifstream request(path);
    if (!request) return;
    virtual_monitors::Mode mode{};
    unsigned portrait = 0;
    const bool valid = bool(request >> mode.width >> mode.height >> portrait) && portrait <= 1;
    request.close();
    if (!DeleteFileW(path.c_str())) return;

    LONG status = ERROR_INVALID_PARAMETER;
    if (valid) {
        mode.portrait = portrait == 1;
        MonitorLock lock;
        status = lock.acquired() ? virtual_monitors::setMode(owned, mode) : ERROR_BUSY;
    }
    writeMessage(directory, std::to_string(status), L"mode.result");
}

int lease(const fs::path &directory, DWORD parent) {
    HANDLE owner = OpenProcess(SYNCHRONIZE, FALSE, parent);
    if (!owner) return 2;
    DISPLAYCONFIG_PATH_INFO owned{};
    LONG status;
    {
        MonitorLock lock;
        status = lock.acquired() ? virtual_monitors::enable(owned) : ERROR_BUSY;
    }
    if (status != ERROR_SUCCESS) {
        writeMessage(directory, "error " + std::to_string(status));
        CloseHandle(owner);
        return 1;
    }
    std::wstring name;
    for (int attempt = 0; attempt < 30; ++attempt) {
        name = virtual_monitors::sourceName(owned);
        const auto available = monitors();
        if (std::any_of(available.begin(), available.end(), [&](const auto &monitor) { return monitor.name == name; })) break;
        name.clear();
        Sleep(100);
    }
    std::string modes;
    if (!name.empty()) {
        for (const auto &mode : virtual_monitors::modesFor(name)) {
            modes += std::to_string(mode.width) + " " + std::to_string(mode.height) + " "
                + (mode.portrait ? "1\n" : "0\n");
        }
        writeMessage(directory, modes, L"modes");
    }
    if (!name.empty() && writeMessage(directory, displayId(name))) {
        while (!fs::exists(directory / L"stop") && WaitForSingleObject(owner, 100) == WAIT_TIMEOUT) {
            checkModeRequest(directory, owned);
        }
    } else {
        writeMessage(directory, "error " + std::to_string(ERROR_DEVICE_NOT_CONNECTED));
    }
    {
        MonitorLock lock;
        status = lock.acquired() ? virtual_monitors::disable(owned) : ERROR_BUSY;
    }
    if (status != ERROR_SUCCESS) writeMessage(directory, "error " + std::to_string(status));
    CloseHandle(owner);
    return status == ERROR_SUCCESS ? 0 : 1;
}

constexpr GUID displayClass = {0x4d36e968, 0xe325, 0x11ce, {0xbf,0xc1,0x08,0x00,0x2b,0xe1,0x03,0x18}};

bool driverRegistered() {
    const auto devices = SetupDiGetClassDevsW(&displayClass, nullptr, nullptr, DIGCF_PRESENT);
    if (devices == INVALID_HANDLE_VALUE) return false;
    bool found = false;
    SP_DEVINFO_DATA device{};
    device.cbSize = sizeof(device);
    for (DWORD index = 0; SetupDiEnumDeviceInfo(devices, index, &device); ++index) {
        wchar_t ids[512]{};
        if (SetupDiGetDeviceRegistryPropertyW(devices, &device, SPDRP_HARDWAREID, nullptr,
            reinterpret_cast<BYTE *>(ids), sizeof(ids), nullptr) && _wcsicmp(ids, L"Root\\MttVDD") == 0) {
            found = true;
            break;
        }
    }
    SetupDiDestroyDeviceInfoList(devices);
    return found;
}

int registerDriver() {
    if (driverRegistered()) return 0;
    static constexpr wchar_t hardwareId[] = L"Root\\MttVDD\0";
    const auto devices = SetupDiCreateDeviceInfoList(&displayClass, nullptr);
    if (devices == INVALID_HANDLE_VALUE) return 1;
    SP_DEVINFO_DATA device{};
    device.cbSize = sizeof(device);
    const BOOL registered = SetupDiCreateDeviceInfoW(devices, L"MTTVDD", &displayClass, nullptr, nullptr,
        DICD_GENERATE_ID, &device) && SetupDiSetDeviceRegistryPropertyW(devices, &device, SPDRP_HARDWAREID,
        reinterpret_cast<const BYTE *>(hardwareId), sizeof(hardwareId))
        && SetupDiCallClassInstaller(DIF_REGISTERDEVICE, devices, &device);
    SetupDiDestroyDeviceInfoList(devices);
    return registered ? 0 : 1;
}

int parkDriver() {
    MonitorLock lock;
    if (!lock.acquired()) return 1;
    virtual_monitors::Topology topology;
    if (!topology.read(QDC_ONLY_ACTIVE_PATHS)) return 1;
    std::erase_if(topology.paths, [](const auto &path) {
        return virtual_monitors::isMttAdapter(path.targetInfo.adapterId);
    });
    return !topology.paths.empty() && topology.apply() == ERROR_SUCCESS ? 0 : 1;
}

int capture(const std::string &id, const fs::path &directory, DWORD parent, unsigned maxWidth,
            unsigned maxHeight, unsigned fps) {
    if (fps < 1 || fps > 120 || maxWidth < 320 || maxHeight < 200 || maxWidth > 3840 || maxHeight > 2160) return 2;
    HANDLE owner = OpenProcess(SYNCHRONIZE, FALSE, parent);
    if (!owner) return 2;
    Frame frame;
    PanelInput input;
    unsigned sequence = 0;
    auto refresh = Clock::time_point::min();
    const auto interval = std::chrono::microseconds(1000000 / fps);
    RECT area{};
    std::string displayKey;
    while (WaitForSingleObject(owner, 0) == WAIT_TIMEOUT && !fs::exists(directory / L"stop")) {
        const auto start = Clock::now();
        if (start >= refresh) {
            const auto available = monitors();
            const auto found = std::find_if(available.begin(), available.end(),
                [&id, &displayKey](const Monitor &monitor) {
                    return displayKey.empty() ? displayId(monitor.name) == id : monitorKey(monitor.name) == displayKey;
                });
            if (found == available.end()) break;
            if (displayKey.empty()) displayKey = monitorKey(found->name);
            area = found->area;
            refresh = start + std::chrono::milliseconds(500);
        }
        input.consume(directory, area, maxWidth, maxHeight);
        const double width = area.right - area.left, height = area.bottom - area.top;
        const auto fittedWidth = width < height ? maxHeight : maxWidth;
        const auto fittedHeight = width < height ? maxWidth : maxHeight;
        const double scale = std::min({1.0, fittedWidth / width, fittedHeight / height});
        if (!frame.allocate(static_cast<unsigned>(std::lround(width * scale)),
                            static_cast<unsigned>(std::lround(height * scale)))) break;
        if (!++sequence) ++sequence;
        frame.write(area, sequence, directory / L"frame.rgba");
        const auto remaining = std::chrono::duration_cast<std::chrono::milliseconds>(start + interval - Clock::now());
        if (remaining.count() > 0) WaitForSingleObject(owner, static_cast<DWORD>(remaining.count()));
    }
    CloseHandle(owner);
    return sequence ? 0 : 1;
}
}  // namespace

int wmain(int argc, wchar_t **argv) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    if (argc == 2 && std::wstring(argv[1]) == L"--monitors") return list();
    if (argc == 2 && std::wstring(argv[1]) == L"--has-vdd") return driverRegistered() ? 0 : 1;
    if (argc == 2 && std::wstring(argv[1]) == L"--register-vdd") return registerDriver();
    if (argc == 2 && std::wstring(argv[1]) == L"--park-vdd") return parkDriver();
    if (argc == 4 && std::wstring(argv[1]) == L"--lease-vdd") {
        try {
            return lease(fs::path(argv[2]), std::stoul(argv[3]));
        } catch (const std::exception &) {
            return 2;
        }
    }
    if (argc != 8 || std::wstring(argv[1]) != L"--capture") return 2;
    try {
        const std::wstring id = argv[2];
        return capture(std::string(id.begin(), id.end()), fs::path(argv[3]), std::stoul(argv[4]),
                       std::stoul(argv[5]), std::stoul(argv[6]), std::stoul(argv[7]));
    } catch (const std::exception &) {
        return 2;
    }
}
