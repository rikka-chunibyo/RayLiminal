// Captures a Windows desktop monitor and relays basic input to windows on it.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include "virtual_monitors.h"
#include <setupapi.h>
#include <timeapi.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <cwctype>
#include <iterator>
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
        if (sw == LONG(width) && sh == LONG(height)) {
            if (!BitBlt(canvas, 0, 0, sw, sh, screen, area.left, area.top, SRCCOPY | CAPTUREBLT)) return false;
        } else {
            // By default, GDI combines the pixels it leaves out with AND. Light text on a dark page then disappears.
            SetStretchBltMode(canvas, HALFTONE);
            SetBrushOrgEx(canvas, 0, 0, nullptr);
            if (!StretchBlt(canvas, 0, 0, width, height, screen, area.left, area.top, sw, sh,
                            SRCCOPY | CAPTUREBLT)) return false;
        }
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
    static constexpr WPARAM masks[] = {MK_LBUTTON, MK_RBUTTON, MK_MBUTTON};
    static constexpr UINT presses[] = {WM_LBUTTONDOWN, WM_RBUTTONDOWN, WM_MBUTTONDOWN};
    static constexpr UINT secondPresses[] = {WM_LBUTTONDBLCLK, WM_RBUTTONDBLCLK, WM_MBUTTONDBLCLK};
    static constexpr UINT releases[] = {WM_LBUTTONUP, WM_RBUTTONUP, WM_MBUTTONUP};
    HWND keyboard = nullptr;
    HWND dragging = nullptr;
    WPARAM buttons = 0;
    POINT last{};
    HWND clicked = nullptr;
    unsigned clickedButton = 0;
    POINT clickedPoint{};
    ULONGLONG clickedTime = 0;

    static void post(HWND window, POINT point, UINT message, WPARAM wParam) {
        RECT seen{}, own{};
        if (!ScreenToClient(window, &point) || !GetClientRect(window, &seen)) return;
        // On a scaled display, an app that is not aware of it counts in larger units than pixels.
        const auto context = SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(window));
        if (GetClientRect(window, &own) && seen.right > 0 && seen.bottom > 0) {
            point = {MulDiv(point.x, own.right, seen.right), MulDiv(point.y, own.bottom, seen.bottom)};
        }
        if (message == WM_MOUSEWHEEL) ClientToScreen(window, &point);
        SetThreadDpiAwarenessContext(context);
        PostMessageW(window, message, wParam, MAKELPARAM(point.x, point.y));
    }

    // Windows makes double clicks only from real mouse input, not from posted messages.
    bool isSecondClick(HWND window, POINT point, unsigned button) {
        const auto now = GetTickCount64();
        // The head moves between two clicks, so they can be further apart than with a mouse on a desk.
        const bool second = window && window == clicked && button == clickedButton
            && now - clickedTime <= GetDoubleClickTime()
            && std::abs(point.x - clickedPoint.x) <= 16 && std::abs(point.y - clickedPoint.y) <= 16;
        clicked = second ? nullptr : window;
        clickedButton = button;
        clickedPoint = point;
        clickedTime = now;
        return second && (GetClassLongPtrW(window, GCL_STYLE) & CS_DBLCLKS);
    }

    void pointer(const RECT &area, LONG x, LONG y, unsigned button, bool down) {
        if (IsRectEmpty(&area)) return;
        // The display can have become smaller since. Without its release, a button would stay down.
        const POINT point{std::clamp(area.left + x, area.left, area.right - 1),
                          std::clamp(area.top + y, area.top, area.bottom - 1)};
        // A menu, for example, can close while the button is still down on it.
        if (!IsWindow(dragging)) dragging = nullptr;
        const HWND window = dragging ? dragging : WindowFromPoint(point);
        last = point;
        if (button == 0) {
            post(window, point, WM_MOUSEMOVE, buttons);
        } else if (button <= 3) {
            const auto i = button - 1;
            auto message = releases[i];
            if (down) {
                message = isSecondClick(window, point, button) ? secondPresses[i] : presses[i];
                dragging = window;
                keyboard = window;
                buttons |= masks[i];
            } else {
                buttons &= ~masks[i];
                if (!buttons) dragging = nullptr;
            }
            post(window, point, message, buttons);
        } else if ((button == 4 || button == 5) && down) {
            post(window, point, WM_MOUSEWHEEL, MAKEWPARAM(buttons, button == 4 ? WHEEL_DELTA : -WHEEL_DELTA));
        }
    }

    // Ends a drag when the rest of it cannot arrive any more.
    void release() {
        for (unsigned i = 0; i < std::size(masks); ++i) {
            if (!(buttons & masks[i])) continue;
            buttons &= ~masks[i];
            post(dragging, last, releases[i], buttons);
        }
        dragging = nullptr;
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
            UINT scan = MapVirtualKeyW(value, MAPVK_VK_TO_VSC);
            // Without this mark, the arrow, Home, End, Page and Delete keys are those of the number pad.
            if ((value >= VK_PRIOR && value <= VK_DOWN) || value == VK_DELETE) scan |= KF_EXTENDED;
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
            if (!stream) break;
            std::string action;
            LONG values[4]{};
            int count = 0;
            stream >> action;
            while (count < 4 && stream >> values[count]) ++count;
            stream.close();
            const bool isKey = action == "key" && count == 2, text = values[1] != 0;
            // The app queues the character of a key such as Enter behind everything that is already
            // there. Text that follows it waits for the next round, or it would come first.
            if (isKey && text && translating) break;
            // Another program can hold the file for a moment. Acting on it now would do it twice.
            if (!fs::remove(command, error)) break;
            if (isKey) {
                translating = translating || !text;
                key(static_cast<unsigned>(values[0]), text);
            } else if (action == "pointer" && count == 4) {
                pointer(area, values[0], values[1], static_cast<unsigned>(values[2]), values[3] != 0);
            } else if (action == "resolution" && count == 2 && values[0] >= 320 && values[0] <= 3840
                       && values[1] >= 200 && values[1] <= 2160) {
                maxWidth = static_cast<unsigned>(values[0]);
                maxHeight = static_cast<unsigned>(values[1]);
            }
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

void checkModeRequest(const fs::path &directory, const DISPLAYCONFIG_PATH_INFO &owned, virtual_monitors::Mode &current) {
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
        if (status == ERROR_SUCCESS) current = mode;
    }
    writeMessage(directory, std::to_string(status), L"mode.result");
}

// Says which display is on. It stays open while the helper runs, so that cleanLeases can tell when one was killed.
HANDLE markTarget(const fs::path &directory, const DISPLAYCONFIG_PATH_INFO &owned) {
    DWORD written = 0;
    const HANDLE file = CreateFileW((directory / L"target").c_str(), GENERIC_WRITE, FILE_SHARE_DELETE, nullptr,
                                    CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file != INVALID_HANDLE_VALUE) WriteFile(file, &owned, sizeof(owned), &written, nullptr);
    return file;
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
    const HANDLE target = markTarget(directory, owned);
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
    std::error_code error;
    const bool offered = !name.empty() && writeMessage(directory, displayId(name));
    if (offered) {
        const auto stop = directory / L"stop";
        virtual_monitors::Mode mode{};
        int missing = 0;
        for (unsigned round = 1; !fs::exists(stop, error) && WaitForSingleObject(owner, 100) == WAIT_TIMEOUT; ++round) {
            checkModeRequest(directory, owned, mode);
            if (round % 10) continue;
            // When a display is plugged in or wakes up, Windows returns to the displays it has saved. This one is
            // never saved, so turn it on again once Windows is done.
            missing = virtual_monitors::isActive(owned) ? 0 : missing + 1;
            if (missing < 2) continue;
            MonitorLock lock;
            if (lock.acquired() && virtual_monitors::enable(owned, true) == ERROR_SUCCESS && mode.width) {
                virtual_monitors::setMode(owned, mode);
            }
        }
    } else {
        writeMessage(directory, "error " + std::to_string(ERROR_DEVICE_NOT_CONNECTED));
    }
    // Windows refuses this while it is locked or asks for administrator rights, and for the only display.
    // Giving up would leave the screen on the desktop, where nobody can see it.
    for (;; Sleep(1000)) {
        MonitorLock lock;
        status = lock.acquired() ? virtual_monitors::disable(owned) : ERROR_BUSY;
        if (status != ERROR_ACCESS_DENIED && status != ERROR_BUSY) break;
    }
    if (status == ERROR_SUCCESS) {
        // Before it is closed, because another helper can use the same display from now on.
        fs::remove(directory / L"target", error);
    } else {
        writeMessage(directory, "error " + std::to_string(status));
    }
    CloseHandle(target);
    // RayLiminal has nothing more to read here, and can be closed already.
    if (status == ERROR_SUCCESS && offered) fs::remove_all(directory, error);
    CloseHandle(owner);
    return status == ERROR_SUCCESS ? 0 : 1;
}

// Turns off the displays of helpers that were killed, and removes their folders.
int cleanLeases(const fs::path &folder) {
    std::error_code error;
    for (fs::directory_iterator entry(folder, error), end; !error && entry != end; entry.increment(error)) {
        const auto directory = entry->path();
        if (directory.filename().wstring().rfind(L"windows-lease-", 0) != 0) continue;
        std::error_code ignored;
        DISPLAYCONFIG_PATH_INFO owned{};
        DWORD size = 0;
        // This fails while the helper still runs.
        const HANDLE target = CreateFileW((directory / L"target").c_str(), GENERIC_READ, 0, nullptr, OPEN_EXISTING, 0, nullptr);
        if (target == INVALID_HANDLE_VALUE) {
            // One without the file turned nothing on, or has just started.
            if (GetLastError() == ERROR_FILE_NOT_FOUND && fs::last_write_time(directory, ignored)
                    < fs::file_time_type::clock::now() - std::chrono::hours(24)) fs::remove_all(directory, ignored);
            continue;
        }
        const bool valid = ReadFile(target, &owned, sizeof(owned), &size, nullptr) && size == sizeof(owned);
        CloseHandle(target);
        MonitorLock lock;
        const LONG status = !valid ? ERROR_SUCCESS : lock.acquired() ? virtual_monitors::disable(owned) : ERROR_BUSY;
        // Windows gives its displays new numbers when it starts, and then none of them is on by itself.
        if (status == ERROR_SUCCESS || status == ERROR_DEVICE_NOT_CONNECTED) fs::remove_all(directory, ignored);
    }
    return 0;
}

// The number and start time of a running process, or nothing. Windows gives the number to another process later.
std::string identity(DWORD id) {
    const HANDLE process = OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, FALSE, id);
    if (!process) return "";
    FILETIME created{}, unused{};
    const bool running = WaitForSingleObject(process, 0) == WAIT_TIMEOUT
        && GetProcessTimes(process, &created, &unused, &unused, &unused);
    CloseHandle(process);
    if (!running) return "";
    return std::to_string(id) + " " + std::to_string(uint64_t(created.dwHighDateTime) << 32 | created.dwLowDateTime);
}

// Global shortcuts for RayLiminal. Each press of a letter with Ctrl, Alt and Shift writes that letter to the
// output. One that another program uses is written once in lower case. Windows frees the keys when this ends.
int shortcuts(DWORD parent, const std::wstring &letters) {
    const HANDLE owner = OpenProcess(SYNCHRONIZE, FALSE, parent);
    if (!owner) return 2;
    bool connected = true;
    const auto report = [&connected](wchar_t letter) {
        const char byte = static_cast<char>(letter);
        DWORD written = 0;
        connected = connected && WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), &byte, 1, &written, nullptr);
    };
    constexpr int held = -1;
    std::vector<int> failures(letters.size());
    while (connected) {
        bool complete = true;
        for (size_t i = 0; i < letters.size(); ++i) {
            if (failures[i] == held) continue;
            if (RegisterHotKey(nullptr, static_cast<int>(i), MOD_CONTROL | MOD_ALT | MOD_SHIFT | MOD_NOREPEAT, letters[i])) {
                failures[i] = held;
                continue;
            }
            complete = false;
            // The helper of the last view can still be closing, so the first failure says nothing.
            if (++failures[i] == 2) report(std::towlower(letters[i]));
        }
        const auto wait = MsgWaitForMultipleObjects(1, &owner, FALSE, complete ? INFINITE : 1000, QS_ALLINPUT);
        if (wait != WAIT_OBJECT_0 + 1 && wait != WAIT_TIMEOUT) break;
        MSG message;
        while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
            if (message.message != WM_HOTKEY || message.wParam >= letters.size()) continue;
            // Only the process that gets the key may take the keyboard. Hiding everything does that in RayLiminal.
            AllowSetForegroundWindow(parent);
            report(letters[message.wParam]);
        }
    }
    CloseHandle(owner);
    return 0;
}

constexpr GUID displayClass = {0x4d36e968, 0xe325, 0x11ce, {0xbf,0xc1,0x08,0x00,0x2b,0xe1,0x03,0x18}};

// A device without a driver is what an installation that failed halfway leaves.
bool deviceRegistered(bool withDriver) {
    const auto devices = SetupDiGetClassDevsW(&displayClass, nullptr, nullptr, DIGCF_PRESENT);
    if (devices == INVALID_HANDLE_VALUE) return false;
    bool found = false;
    SP_DEVINFO_DATA device{};
    device.cbSize = sizeof(device);
    for (DWORD index = 0; SetupDiEnumDeviceInfo(devices, index, &device); ++index) {
        wchar_t ids[512]{};
        if (SetupDiGetDeviceRegistryPropertyW(devices, &device, SPDRP_HARDWAREID, nullptr,
            reinterpret_cast<BYTE *>(ids), sizeof(ids), nullptr) && _wcsicmp(ids, L"Root\\MttVDD") == 0
            && (!withDriver || SetupDiGetDeviceRegistryPropertyW(devices, &device, SPDRP_DRIVER, nullptr,
                reinterpret_cast<BYTE *>(ids), sizeof(ids), nullptr))) {
            found = true;
            break;
        }
    }
    SetupDiDestroyDeviceInfoList(devices);
    return found;
}

int registerDriver() {
    if (deviceRegistered(false)) return 0;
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
    LONG status = ERROR_SUCCESS;
    // The new displays arrive one after another, and Windows extends the desktop onto each of them.
    for (int attempt = 0; attempt < 10; ++attempt, Sleep(500)) {
        MonitorLock lock;
        virtual_monitors::Topology topology;
        status = lock.acquired() ? topology.read(QDC_ONLY_ACTIVE_PATHS) : ERROR_BUSY;
        if (status != ERROR_SUCCESS || !std::erase_if(topology.paths, [](const auto &path) {
                return virtual_monitors::isMttAdapter(path.targetInfo.adapterId);
            })) continue;
        // Windows must remember this, or they are back after a restart.
        status = topology.paths.empty() ? ERROR_BUSY : topology.apply(SDC_SAVE_TO_DATABASE);
    }
    return status == ERROR_SUCCESS ? 0 : 1;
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
    int missing = 0;
    std::error_code error;
    const auto stop = directory / L"stop";
    // Otherwise a wait takes up to 16 ms longer than asked, which is a whole frame.
    timeBeginPeriod(1);
    while (WaitForSingleObject(owner, 0) == WAIT_TIMEOUT && !fs::exists(stop, error)) {
        const auto start = Clock::now();
        if (start >= refresh) {
            const auto available = monitors();
            const auto found = std::find_if(available.begin(), available.end(),
                [&id, &displayKey](const Monitor &monitor) {
                    return displayKey.empty() ? displayId(monitor.name) == id : monitorKey(monitor.name) == displayKey;
                });
            if (found == available.end()) {
                // A display can be away for a moment while Windows wakes up or another one is plugged in. Clicks on
                // the last picture would reach whatever is there now.
                if (displayKey.empty() || ++missing > 100) break;
                input.release();
                input.consume(directory, {}, maxWidth, maxHeight);
                WaitForSingleObject(owner, 100);
                continue;
            }
            missing = 0;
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
    input.release();
    CloseHandle(owner);
    fs::remove_all(directory, error);
    return sequence ? 0 : 1;
}
}  // namespace

int wmain(int argc, wchar_t **argv) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    if (argc == 2 && std::wstring(argv[1]) == L"--monitors") return list();
    if (argc == 2 && std::wstring(argv[1]) == L"--has-vdd") return deviceRegistered(true) ? 0 : 1;
    if (argc == 2 && std::wstring(argv[1]) == L"--register-vdd") return registerDriver();
    if (argc == 2 && std::wstring(argv[1]) == L"--park-vdd") return parkDriver();
    if (argc == 3 && std::wstring(argv[1]) == L"--clean-vdd") return cleanLeases(argv[2]);
    if (argc == 3 && std::wstring(argv[1]) == L"--identity") {
        const auto text = identity(std::wcstoul(argv[2], nullptr, 10));
        std::cout << text << std::endl;
        return text.empty() ? 1 : 0;
    }
    if (argc == 4) {
        try {
            if (std::wstring(argv[1]) == L"--lease-vdd") return lease(fs::path(argv[2]), std::stoul(argv[3]));
            if (std::wstring(argv[1]) == L"--shortcuts") return shortcuts(std::stoul(argv[2]), argv[3]);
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
