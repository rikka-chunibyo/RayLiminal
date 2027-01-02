#pragma once

#include <windows.h>
#include <cfgmgr32.h>

#include <algorithm>
#include <vector>
#include <string>

namespace virtual_monitors {

struct Topology {
    std::vector<DISPLAYCONFIG_PATH_INFO> paths;
    std::vector<DISPLAYCONFIG_MODE_INFO> modes;

    LONG read(UINT32 flags) {
        LONG result = ERROR_INSUFFICIENT_BUFFER;
        for (int attempt = 0; attempt < 3 && result == ERROR_INSUFFICIENT_BUFFER; ++attempt) {
            UINT32 pathCount = 0, modeCount = 0;
            result = GetDisplayConfigBufferSizes(flags, &pathCount, &modeCount);
            if (result != ERROR_SUCCESS) break;
            paths.resize(pathCount);
            modes.resize(modeCount);
            result = QueryDisplayConfig(flags, &pathCount, paths.data(), &modeCount, modes.data(), nullptr);
            if (result != ERROR_SUCCESS) continue;
            paths.resize(pathCount);
            modes.resize(modeCount);
        }
        return result;
    }

    // The main display is always the one at 0, 0. When that one was taken out, the first of the others follows.
    void placeMain() {
        const auto position = [&](const auto &path) {
            const auto index = path.sourceInfo.modeInfoIdx;
            return index < modes.size() ? modes[index].sourceMode.position : POINTL{};
        };
        if (paths.empty() || std::any_of(paths.begin(), paths.end(), [&](const auto &path) {
                return position(path).x == 0 && position(path).y == 0;
            })) return;
        const auto first = position(paths.front());
        for (auto &mode : modes) {
            if (mode.infoType != DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE) continue;
            mode.sourceMode.position.x -= first.x;
            mode.sourceMode.position.y -= first.y;
        }
    }

    LONG apply(UINT32 extra = 0) {
        placeMain();
        const UINT32 flags = SDC_USE_SUPPLIED_DISPLAY_CONFIG;
        const auto pathCount = static_cast<UINT32>(paths.size());
        const auto modeCount = static_cast<UINT32>(modes.size());
        const auto valid = SetDisplayConfig(pathCount, paths.data(), modeCount, modes.data(), flags | SDC_VALIDATE);
        if (valid != ERROR_SUCCESS) return valid;
        return SetDisplayConfig(pathCount, paths.data(), modeCount, modes.data(), flags | SDC_APPLY | extra);
    }
};

inline bool sameAdapter(LUID first, LUID second) {
    return first.HighPart == second.HighPart && first.LowPart == second.LowPart;
}

inline bool isMttAdapter(LUID adapter) {
    DISPLAYCONFIG_ADAPTER_NAME name{};
    name.header = {DISPLAYCONFIG_DEVICE_INFO_GET_ADAPTER_NAME, sizeof(name), adapter, 0};
    if (DisplayConfigGetDeviceInfo(&name.header) != ERROR_SUCCESS) return false;
    std::wstring instance = name.adapterDevicePath;
    if (instance.rfind(L"\\\\?\\", 0) != 0) return false;
    instance.erase(0, 4);
    const auto suffix = instance.rfind(L"#{");
    if (suffix == std::wstring::npos) return false;
    instance.resize(suffix);
    std::replace(instance.begin(), instance.end(), L'#', L'\\');
    DEVINST device{};
    if (CM_Locate_DevNodeW(&device, instance.data(), CM_LOCATE_DEVNODE_NORMAL) != CR_SUCCESS) return false;
    wchar_t ids[512]{};
    ULONG bytes = sizeof(ids);
    if (CM_Get_DevNode_Registry_PropertyW(device, CM_DRP_HARDWAREID, nullptr, ids, &bytes, 0) != CR_SUCCESS) return false;
    return _wcsicmp(ids, L"Root\\MttVDD") == 0 || _wcsicmp(ids, L"MttVDD") == 0;
}

inline bool sameTarget(const DISPLAYCONFIG_PATH_INFO &a, const DISPLAYCONFIG_PATH_INFO &b) {
    return a.targetInfo.id == b.targetInfo.id && sameAdapter(a.targetInfo.adapterId, b.targetInfo.adapterId);
}

inline bool sameSource(const DISPLAYCONFIG_PATH_INFO &a, const DISPLAYCONFIG_PATH_INFO &b) {
    return a.sourceInfo.id == b.sourceInfo.id && sameAdapter(a.sourceInfo.adapterId, b.sourceInfo.adapterId);
}

inline std::wstring sourceName(const DISPLAYCONFIG_PATH_INFO &path) {
    DISPLAYCONFIG_SOURCE_DEVICE_NAME name{};
    name.header = {DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME, sizeof(name), path.sourceInfo.adapterId, path.sourceInfo.id};
    if (DisplayConfigGetDeviceInfo(&name.header) != ERROR_SUCCESS) return {};
    return name.viewGdiDeviceName;
}

// Is this display still on? Without an answer, such as while Windows is locked, nothing is known to be wrong.
inline bool isActive(const DISPLAYCONFIG_PATH_INFO &owned) {
    Topology active;
    return active.read(QDC_ONLY_ACTIVE_PATHS) != ERROR_SUCCESS
        || std::any_of(active.paths.begin(), active.paths.end(), [&](const auto &path) { return sameTarget(path, owned); });
}

// Turns on a free virtual display, or with "again" the one that was selected before.
inline LONG enable(DISPLAYCONFIG_PATH_INFO &selected, bool again = false) {
    Topology topology;
    if (const auto status = topology.read(QDC_ALL_PATHS)) return status;
    auto all = topology.paths;
    std::erase_if(topology.paths, [](const auto &path) { return !(path.flags & DISPLAYCONFIG_PATH_ACTIVE); });
    if (topology.paths.empty()) return ERROR_NOT_SUPPORTED;
    LONG failure = ERROR_NO_MORE_ITEMS;
    for (auto candidate : all) {
        if (!candidate.targetInfo.targetAvailable || (again && !sameTarget(candidate, selected))
            || !isMttAdapter(candidate.targetInfo.adapterId)
            || std::any_of(topology.paths.begin(), topology.paths.end(), [&](const auto &path) {
                return sameTarget(path, candidate) || sameSource(path, candidate);
            })) continue;
        DISPLAYCONFIG_TARGET_PREFERRED_MODE preferred{};
        preferred.header = {DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_PREFERRED_MODE, sizeof(preferred),
                            candidate.targetInfo.adapterId, candidate.targetInfo.id};
        if (DisplayConfigGetDeviceInfo(&preferred.header) != ERROR_SUCCESS) continue;
        LONG right = 0;
        for (const auto &path : topology.paths) {
            if (path.sourceInfo.modeInfoIdx >= topology.modes.size()) return ERROR_NOT_SUPPORTED;
            const auto &source = topology.modes[path.sourceInfo.modeInfoIdx].sourceMode;
            right = std::max(right, source.position.x + static_cast<LONG>(source.width));
        }
        DISPLAYCONFIG_MODE_INFO source{};
        source.infoType = DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE;
        source.id = candidate.sourceInfo.id;
        source.adapterId = candidate.sourceInfo.adapterId;
        source.sourceMode = {preferred.width, preferred.height, DISPLAYCONFIG_PIXELFORMAT_32BPP, {right, 0}};
        DISPLAYCONFIG_MODE_INFO target{};
        target.infoType = DISPLAYCONFIG_MODE_INFO_TYPE_TARGET;
        target.id = candidate.targetInfo.id;
        target.adapterId = candidate.targetInfo.adapterId;
        target.targetMode = preferred.targetMode;
        candidate.flags |= DISPLAYCONFIG_PATH_ACTIVE;
        candidate.sourceInfo.modeInfoIdx = static_cast<UINT32>(topology.modes.size());
        candidate.targetInfo.modeInfoIdx = candidate.sourceInfo.modeInfoIdx + 1;
        candidate.targetInfo.rotation = DISPLAYCONFIG_ROTATION_IDENTITY;
        candidate.targetInfo.scaling = DISPLAYCONFIG_SCALING_IDENTITY;
        candidate.targetInfo.refreshRate = preferred.targetMode.targetVideoSignalInfo.vSyncFreq;
        candidate.targetInfo.scanLineOrdering = preferred.targetMode.targetVideoSignalInfo.scanLineOrdering;
        topology.paths.push_back(candidate);
        topology.modes.push_back(source);
        topology.modes.push_back(target);
        failure = topology.apply();
        if (failure == ERROR_SUCCESS) {
            selected = candidate;
            return failure;
        }
        topology.paths.pop_back();
        topology.modes.resize(topology.modes.size() - 2);
    }
    return failure;
}

struct Mode {
    UINT32 width;
    UINT32 height;
    bool portrait;
};

inline bool validMode(const Mode &mode) {
    return mode.width >= 320 && mode.width <= 3840 && mode.height >= 200 && mode.height <= 2160
        && mode.width >= mode.height;
}

// Report the modes Windows exposes in either orientation, with dimensions in landscape order.
inline std::vector<Mode> modesFor(const std::wstring &name) {
    std::vector<Mode> result;
    for (DWORD index = 0;; ++index) {
        DEVMODEW mode{};
        mode.dmSize = sizeof(mode);
        if (!EnumDisplaySettingsExW(name.c_str(), index, &mode, EDS_ROTATEDMODE)) break;
        if (mode.dmBitsPerPel != 32) continue;
        const bool portrait = mode.dmDisplayOrientation == DMDO_90 || mode.dmDisplayOrientation == DMDO_270;
        const Mode size{portrait ? mode.dmPelsHeight : mode.dmPelsWidth,
                        portrait ? mode.dmPelsWidth : mode.dmPelsHeight, portrait};
        if (validMode(size) && !std::any_of(result.begin(), result.end(), [&](const Mode &other) {
                return other.width == size.width && other.height == size.height && other.portrait == size.portrait;
            })) result.push_back(size);
    }
    return result;
}

inline LONG setMode(const DISPLAYCONFIG_PATH_INFO &owned, const Mode &mode) {
    if (!validMode(mode) || !isMttAdapter(owned.targetInfo.adapterId)) return ERROR_INVALID_PARAMETER;
    Topology active;
    if (const auto status = active.read(QDC_ONLY_ACTIVE_PATHS)) return status;
    auto path = std::find_if(active.paths.begin(), active.paths.end(), [&](const auto &candidate) {
        return sameTarget(candidate, owned);
    });
    if (path == active.paths.end()) return ERROR_DEVICE_NOT_CONNECTED;
    if (path->sourceInfo.modeInfoIdx >= active.modes.size() ||
        std::count_if(active.paths.begin(), active.paths.end(), [&](const auto &other) {
            return sameSource(other, *path);
        }) != 1) return ERROR_NOT_SUPPORTED;
    const auto name = sourceName(*path);
    if (name.empty()) return ERROR_DEVICE_NOT_CONNECTED;
    DEVMODEW current{};
    current.dmSize = sizeof(current);
    if (!EnumDisplaySettingsExW(name.c_str(), ENUM_CURRENT_SETTINGS, &current, 0)) return ERROR_NOT_SUPPORTED;
    const DWORD width = mode.portrait ? mode.height : mode.width;
    const DWORD height = mode.portrait ? mode.width : mode.height;
    if (current.dmPelsWidth == width && current.dmPelsHeight == height
        && current.dmDisplayOrientation == (mode.portrait ? DMDO_90 : DMDO_DEFAULT)) return ERROR_SUCCESS;

    DEVMODEW choice{};
    for (DWORD index = 0;; ++index) {
        DEVMODEW candidate{};
        candidate.dmSize = sizeof(candidate);
        if (!EnumDisplaySettingsExW(name.c_str(), index, &candidate, EDS_ROTATEDMODE)) break;
        if (candidate.dmBitsPerPel != current.dmBitsPerPel || candidate.dmPelsWidth != width
            || candidate.dmPelsHeight != height
            || candidate.dmDisplayOrientation != (mode.portrait ? DMDO_90 : DMDO_DEFAULT)) continue;
        if (choice.dmSize == 0 || candidate.dmDisplayFrequency == current.dmDisplayFrequency) choice = candidate;
        if (candidate.dmDisplayFrequency == current.dmDisplayFrequency) break;
    }
    if (choice.dmSize == 0) return ERROR_NOT_SUPPORTED;
    choice.dmFields = DM_BITSPERPEL | DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYORIENTATION | DM_DISPLAYFREQUENCY;
    const auto tested = ChangeDisplaySettingsExW(name.c_str(), &choice, nullptr, CDS_TEST, nullptr);
    if (tested != DISP_CHANGE_SUCCESSFUL) return tested;
    return ChangeDisplaySettingsExW(name.c_str(), &choice, nullptr, 0, nullptr);
}

inline LONG disable(const DISPLAYCONFIG_PATH_INFO &owned) {
    Topology active;
    if (const auto status = active.read(QDC_ONLY_ACTIVE_PATHS)) return status;
    if (!isMttAdapter(owned.targetInfo.adapterId)) return ERROR_DEVICE_NOT_CONNECTED;
    const auto count = std::erase_if(active.paths, [&](const auto &path) { return sameTarget(path, owned); });
    if (!count) return ERROR_SUCCESS;
    // Windows needs one display. The glasses can have been the only other one.
    if (active.paths.empty()) return ERROR_BUSY;
    return active.apply();
}

}  // namespace virtual_monitors
