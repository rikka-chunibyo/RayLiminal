#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <windows.h>
#include <setupapi.h>
extern "C" {
#include <hidsdi.h>
}
#include <array>
#include <cstdlib>
#include <cwchar>
#include <cwctype>
#include <string>

namespace {
constexpr size_t report_size = 64;
constexpr DWORD frame_timeout = 100;

struct Handle {
    HANDLE value;
    explicit Handle(HANDLE handle) : value(handle) {}
    ~Handle() { if (value && value != INVALID_HANDLE_VALUE) CloseHandle(value); }
    Handle(const Handle&) = delete;
    Handle& operator=(const Handle&) = delete;
};

bool transfer(HANDLE device, bool write, void* bytes, DWORD size, DWORD& count, DWORD& failure) {
    Handle event(CreateEventW(nullptr, TRUE, FALSE, nullptr));
    if (!event.value) {
        failure = GetLastError();
        return false;
    }
    OVERLAPPED operation{};
    operation.hEvent = event.value;
    BOOL ok = write ? WriteFile(device, bytes, size, &count, &operation)
                    : ReadFile(device, bytes, size, &count, &operation);
    if (ok) return true;
    failure = GetLastError();
    if (failure != ERROR_IO_PENDING) return false;
    if (WaitForSingleObject(event.value, frame_timeout) != WAIT_OBJECT_0) {
        CancelIoEx(device, &operation);
    }
    if (GetOverlappedResult(device, &operation, &count, TRUE)) return true;
    failure = GetLastError();
    return false;
}

bool command(HANDLE device, BYTE code) {
    // Windows adds an explicit report ID byte for an unnumbered HID report.
    std::array<BYTE, report_size + 1> report{};
    report[1] = 0x66;
    report[2] = code;
    DWORD sent = 0;
    DWORD failure = 0;
    return transfer(device, true, report.data(), report.size(), sent, failure) && sent == report.size();
}

HANDLE find_glasses(bool& matched) {
    GUID hid;
    HidD_GetHidGuid(&hid);
    HDEVINFO devices = SetupDiGetClassDevsW(&hid, nullptr, nullptr, DIGCF_PRESENT | DIGCF_DEVICEINTERFACE);
    if (devices == INVALID_HANDLE_VALUE) return INVALID_HANDLE_VALUE;
    HANDLE result = INVALID_HANDLE_VALUE;
    for (DWORD index = 0;; ++index) {
        SP_DEVICE_INTERFACE_DATA interface{};
        interface.cbSize = sizeof(interface);
        if (!SetupDiEnumDeviceInterfaces(devices, nullptr, &hid, index, &interface)) break;
        DWORD required = 0;
        SetupDiGetDeviceInterfaceDetailW(devices, &interface, nullptr, 0, &required, nullptr);
        if (required < sizeof(SP_DEVICE_INTERFACE_DETAIL_DATA_W)) continue;
        std::wstring storage((required + sizeof(wchar_t) - 1) / sizeof(wchar_t), L'\0');
        auto* detail = reinterpret_cast<SP_DEVICE_INTERFACE_DETAIL_DATA_W*>(storage.data());
        detail->cbSize = sizeof(*detail);
        if (!SetupDiGetDeviceInterfaceDetailW(devices, &interface, detail, required, nullptr, nullptr)) continue;
        std::wstring path(detail->DevicePath);
        for (auto& ch : path) ch = static_cast<wchar_t>(towlower(ch));
        if (path.find(L"vid_3941&pid_af50&mi_05") == std::wstring::npos) continue;
        matched = true;
        HANDLE device = CreateFileW(detail->DevicePath, GENERIC_READ | GENERIC_WRITE,
                                    FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING,
                                    FILE_FLAG_OVERLAPPED, nullptr);
        if (device == INVALID_HANDLE_VALUE) continue;
        PHIDP_PREPARSED_DATA data = nullptr;
        HIDP_CAPS caps{};
        bool valid = HidD_GetPreparsedData(device, &data) != FALSE;
        if (valid) {
            valid = HidP_GetCaps(data, &caps) == HIDP_STATUS_SUCCESS;
            HidD_FreePreparsedData(data);
        }
        if (valid && caps.InputReportByteLength == report_size + 1 &&
                     caps.OutputReportByteLength == report_size + 1) {
            result = device;
            break;
        }
        CloseHandle(device);
    }
    SetupDiDestroyDeviceInfoList(devices);
    return result;
}

void stream(SOCKET socket) {
    HANDLE current = INVALID_HANDLE_VALUE;
    bool enabled = false;
    bool matched = false;
    unsigned int session = 0;
    auto deadline = GetTickCount64() + 3500;
    auto next_scan = GetTickCount64();
    ULONGLONG next_status = 0;
    bool stopping = false;
    auto last_round = GetTickCount64();
    while (!stopping) {
        const auto round = GetTickCount64();
        // A round this long means that the computer slept. RayLiminal slept too and could not send its signal.
        if (round - last_round > 3000) deadline = round + 3500;
        last_round = round;
        if (round >= deadline) break;
        BYTE signal;
        for (int index = 0; index < 32 && recv(socket, reinterpret_cast<char*>(&signal), 1, 0) == 1; ++index) {
            if (signal == 0xff) {
                stopping = true;
                break;
            }
            if (signal == 0xfe) deadline = GetTickCount64() + 3500;
            if (current != INVALID_HANDLE_VALUE && signal <= 1) {
                if (!command(current, signal)) {
                    CloseHandle(current);
                    current = INVALID_HANDLE_VALUE;
                    enabled = false;
                    next_status = 0;
                } else if (signal == 1) {
                    enabled = true;
                }
            }
        }
        if (stopping) break;

        auto now = GetTickCount64();
        if (current == INVALID_HANDLE_VALUE && now >= next_scan) {
            matched = false;
            current = find_glasses(matched);
            next_scan = now + 500;
            if (current != INVALID_HANDLE_VALUE) {
                ++session;
                next_status = 0;
            }
        }
        if (now >= next_status) {
            if (current == INVALID_HANDLE_VALUE) {
                const char state = matched ? 3 : 0;
                send(socket, &state, 1, 0);
            } else {
                const char state[] = {2, char(session & 255), char((session >> 8) & 255),
                                      char((session >> 16) & 255), char(session >> 24)};
                send(socket, state, sizeof(state), 0);
            }
            next_status = now + 250;
        }
        if (current == INVALID_HANDLE_VALUE) {
            Sleep(25);
            continue;
        }

        std::array<BYTE, report_size + 1> bytes{};
        DWORD count = 0;
        DWORD failure = 0;
        if (transfer(current, false, bytes.data(), bytes.size(), count, failure)) {
            if (count == bytes.size() && bytes[0] == 0 && bytes[1] == 0x99) {
                bytes[0] = 1;  // Tag raw USB reports separately from bridge status.
                send(socket, reinterpret_cast<char*>(bytes.data()), bytes.size(), 0);
            }
        } else if (failure != ERROR_OPERATION_ABORTED) {
            CloseHandle(current);
            current = INVALID_HANDLE_VALUE;
            enabled = false;
            next_status = 0;
        }
    }
    if (current != INVALID_HANDLE_VALUE) {
        if (enabled) command(current, 2);
        CloseHandle(current);
    }
}
}  // namespace

int WINAPI WinMain(HINSTANCE, HINSTANCE, LPSTR arguments, int) {
    char* end = nullptr;
    long port = std::strtol(arguments, &end, 10);
    if (port < 1 || port > 65535 || *end != '\0') return 1;
    Handle lease(CreateMutexW(nullptr, FALSE, L"Local\\RayLiminalTracking"));
    if (!lease.value) return 1;
    const auto wait = WaitForSingleObject(lease.value, 4000);
    if (wait != WAIT_OBJECT_0 && wait != WAIT_ABANDONED) return 1;
    WSADATA winsock{};
    if (WSAStartup(MAKEWORD(2, 2), &winsock) != 0) return 1;
    SOCKET socket = ::socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (socket == INVALID_SOCKET) {
        WSACleanup();
        return 1;
    }
    sockaddr_in target{};
    target.sin_family = AF_INET;
    target.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    target.sin_port = htons(static_cast<unsigned short>(port));
    u_long nonblocking = 1;
    if (connect(socket, reinterpret_cast<const sockaddr*>(&target), sizeof(target)) == 0 &&
        ioctlsocket(socket, FIONBIO, &nonblocking) == 0) {
        stream(socket);
    }
    closesocket(socket);
    WSACleanup();
    ReleaseMutex(lease.value);
    return 0;
}
