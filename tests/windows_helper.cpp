// Runs on Windows only. Checks the mouse, the picture, the global shortcuts and the cleanup of the desktop helper.
#define wmain capture_main
#include "../windows_bridge/desktop_capture.cpp"
#undef wmain

namespace {
std::vector<std::pair<UINT, LPARAM>> received;
bool passed = true;

LRESULT CALLBACK record(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    if (message == WM_LBUTTONDOWN || message == WM_LBUTTONUP || message == WM_LBUTTONDBLCLK || message == WM_KEYDOWN) {
        received.push_back({message, lParam});
    }
    return DefWindowProcW(window, message, wParam, lParam);
}

void check(const char *name, bool result) {
    std::cout << (result ? "passed  " : "FAILED  ") << name << std::endl;
    passed = passed && result;
}

// The messages since the last call.
std::vector<UINT> messages() {
    MSG message;
    while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) DispatchMessageW(&message);
    std::vector<UINT> result;
    for (const auto &entry : received) result.push_back(entry.first);
    received.clear();
    return result;
}

template<typename Condition> bool waitFor(Condition condition) {
    for (int attempt = 0; attempt < 200; ++attempt, Sleep(50)) if (condition()) return true;
    return false;
}

// Starts this program as the helper.
HANDLE start(std::wstring arguments, HANDLE output, DWORD *id = nullptr) {
    wchar_t path[MAX_PATH];
    GetModuleFileNameW(nullptr, path, MAX_PATH);
    arguments = L"\"" + std::wstring(path) + L"\" " + arguments;
    STARTUPINFOW info{};
    info.cb = sizeof(info);
    info.dwFlags = STARTF_USESTDHANDLES;
    info.hStdOutput = output;
    PROCESS_INFORMATION process{};
    if (!CreateProcessW(nullptr, arguments.data(), nullptr, nullptr, TRUE, 0, nullptr, nullptr, &info, &process)) return nullptr;
    CloseHandle(process.hThread);
    if (id) *id = process.dwProcessId;
    return process.hProcess;
}

HWND makeWindow() {
    return CreateWindowExW(WS_EX_TOPMOST | WS_EX_NOACTIVATE, L"RayLiminalTest", L"", WS_POPUP | WS_VISIBLE,
                           100, 100, 300, 200, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
}

void testInput() {
    WNDCLASSW type{};
    type.style = CS_DBLCLKS;
    type.lpfnWndProc = record;
    type.hInstance = GetModuleHandleW(nullptr);
    type.lpszClassName = L"RayLiminalTest";
    RegisterClassW(&type);
    HWND window = makeWindow();
    messages();
    PanelInput input;
    input.keyboard = window;
    input.key(VK_LEFT, false);
    input.key(VK_RETURN, false);
    MSG message;
    while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) DispatchMessageW(&message);
    check("arrow keys are not those of the number pad", received.size() == 2 && (received[0].second & (KF_EXTENDED << 16))
        && !(received[1].second & (KF_EXTENDED << 16)));
    received.clear();

    if (WindowFromPoint({150, 150}) != window) {
        std::cout << "skipped the mouse, because something covers the test window" << std::endl;
        DestroyWindow(window);
        return;
    }
    const RECT area{0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)};
    const auto click = [&] { input.pointer(area, 150, 150, 1, true); input.pointer(area, 150, 150, 1, false); };
    input.pointer(area, 150, 150, 1, true);
    while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) DispatchMessageW(&message);
    check("a click lands where it was made", received.size() == 1 && received[0].second == MAKELPARAM(50, 50));
    input.pointer(area, 150, 150, 1, false);
    click();
    click();
    check("two clicks make a double click, and the third starts again", messages() == std::vector<UINT>{WM_LBUTTONDOWN,
        WM_LBUTTONUP, WM_LBUTTONDBLCLK, WM_LBUTTONUP, WM_LBUTTONDOWN, WM_LBUTTONUP});
    input.pointer(area, 250, 250, 1, true);
    input.pointer(area, 100000, 150, 1, false);
    check("a release outside the display arrives", messages() == std::vector<UINT>{WM_LBUTTONDOWN, WM_LBUTTONUP}
        && !input.dragging && !input.buttons);
    input.pointer(area, 150, 150, 1, true);
    input.release();
    input.release();
    check("the end of the picture releases the button", messages() == std::vector<UINT>{WM_LBUTTONDOWN, WM_LBUTTONUP});
    input.pointer(area, 150, 250, 1, true);
    DestroyWindow(window);
    input.pointer(area, 150, 250, 1, false);
    messages();
    window = makeWindow();
    click();
    check("a window that closes under the button does not keep the mouse", messages() == std::vector<UINT>{WM_LBUTTONDOWN, WM_LBUTTONUP});
    DestroyWindow(window);
}

// Columns of one black and one white pixel must become gray at half the size, not black.
void testPicture(const fs::path &folder) {
    constexpr int size = 64;
    Frame frame;
    BITMAPINFO info{};
    info.bmiHeader = {sizeof(BITMAPINFOHEADER), size, -size, 1, 32, BI_RGB, 0, 0, 0, 0, 0};
    void *buffer = nullptr;
    const HDC source = CreateCompatibleDC(nullptr);
    const HBITMAP bitmap = CreateDIBSection(source, &info, DIB_RGB_COLORS, &buffer, nullptr, 0);
    const auto previous = SelectObject(source, bitmap);
    for (int i = 0; i < size * size; ++i) static_cast<unsigned *>(buffer)[i] = i % 2 ? 0xffffff : 0;
    const HDC screen = frame.screen;
    const auto picture = folder / L"picture";
    bool gray = frame.allocate(size / 2, size / 2);
    frame.screen = source;
    gray = gray && frame.write({0, 0, size, size}, 1, picture);
    frame.screen = screen;
    std::ifstream file(picture, std::ios::binary);
    const std::string bytes((std::istreambuf_iterator<char>(file)), {});
    gray = gray && bytes.size() == 20 + size * size;
    for (size_t i = 20; gray && i < bytes.size(); i += 4) {
        const auto value = static_cast<unsigned char>(bytes[i]);
        gray = value > 64 && value < 192;
    }
    check("a smaller picture keeps light and dark", gray);
    SelectObject(source, previous);
    DeleteObject(bitmap);
    DeleteDC(source);
}

void testShortcuts() {
    SECURITY_ATTRIBUTES inherited{sizeof(inherited), nullptr, TRUE};
    HANDLE output = nullptr, input = nullptr;
    CreatePipe(&output, &input, &inherited, 0);
    SetHandleInformation(output, HANDLE_FLAG_INHERIT, 0);
    constexpr UINT modifiers = MOD_CONTROL | MOD_ALT | MOD_SHIFT;
    check("the test can take a key", RegisterHotKey(nullptr, 1, modifiers, 'H'));
    DWORD id = 0;
    const HANDLE owner = start(L"--wait", nullptr, &id);
    const HANDLE helper = start(L"--shortcuts " + std::to_wstring(id) + L" RMFH", input);
    std::string text;
    const auto read = [&] {
        char bytes[16];
        DWORD size = 0;
        while (PeekNamedPipe(output, nullptr, 0, nullptr, &size, nullptr) && size
               && ReadFile(output, bytes, sizeof(bytes), &size, nullptr)) text.append(bytes, size);
        return text;
    };
    check("a running process keeps its identity", identity(id).rfind(std::to_string(id) + " ", 0) == 0 && identity(id) == identity(id)
        && identity(id) != identity(GetCurrentProcessId()));
    check("a key that is taken is reported", waitFor([&] { return read() == "h"; }));
    std::vector<INPUT> keys;
    const auto add = [&keys](WORD key, bool down) {
        INPUT event{};
        event.type = INPUT_KEYBOARD;
        event.ki.wVk = key;
        event.ki.dwFlags = down ? 0 : KEYEVENTF_KEYUP;
        keys.push_back(event);
    };
    for (const WORD key : {VK_CONTROL, VK_MENU, VK_SHIFT}) add(key, true);
    // Holding the key repeats it.
    for (int i = 0; i < 3; ++i) add('R', true);
    add('R', false);
    for (int i = 0; i < 2; ++i) { add('M', true); add('M', false); }
    for (const WORD key : {VK_SHIFT, VK_MENU, VK_CONTROL}) add(key, false);
    if (SendInput(static_cast<UINT>(keys.size()), keys.data(), sizeof(INPUT)) == keys.size()) {
        waitFor([&] { return read().size() >= 4; });
        Sleep(200);
        check("the other keys arrive once for each press", read() == "hRMM");
        if (text != "hRMM") std::cout << "        got \"" << text << "\"" << std::endl;
    } else {
        std::cout << "skipped pressing the keys, because this desktop takes no input" << std::endl;
    }
    check("the keys are in use meanwhile", !RegisterHotKey(nullptr, 2, modifiers, 'R'));
    TerminateProcess(owner, 0);
    WaitForSingleObject(owner, 5000);
    check("a process that ended is not running", identity(id).empty());
    check("the helper ends with RayLiminal", WaitForSingleObject(helper, 5000) == WAIT_OBJECT_0);
    check("its keys are free again", RegisterHotKey(nullptr, 2, modifiers, 'R'));
    for (const HANDLE handle : {owner, helper, output, input}) CloseHandle(handle);
}

void testCleanup(const fs::path &folder) {
    for (const wchar_t *name : {L"windows-lease-1-1", L"windows-lease-1-2", L"windows-lease-1-3", L"windows-1-4"}) {
        fs::create_directories(folder / name);
    }
    std::ofstream(folder / L"windows-lease-1-1" / L"target") << "";
    const HANDLE used = markTarget(folder / L"windows-lease-1-2", {});
    cleanLeases(folder);
    check("only the folder of a helper that was killed is removed", !fs::exists(folder / L"windows-lease-1-1")
        && fs::exists(folder / L"windows-lease-1-2") && fs::exists(folder / L"windows-lease-1-3") && fs::exists(folder / L"windows-1-4"));
    CloseHandle(used);

    const auto available = monitors();
    if (available.empty()) return;
    const auto capture = folder / L"windows-1-4";
    const auto id = displayId(available[0].name);
    const HANDLE helper = start(L"--capture " + std::wstring(id.begin(), id.end()) + L" \"" + capture.wstring() + L"\" "
        + std::to_wstring(GetCurrentProcessId()) + L" 640 360 60", nullptr);
    if (!waitFor([&] { return fs::exists(capture / L"frame.rgba"); })) {
        std::cout << "skipped the picture of the desktop, because there is none" << std::endl;
    }
    std::ofstream(capture / L"stop") << "";
    check("the capture ends when asked", WaitForSingleObject(helper, 5000) == WAIT_OBJECT_0);
    check("it removes its folder", !fs::exists(capture));
    CloseHandle(helper);
}
}  // namespace

int wmain(int argc, wchar_t **argv) {
    if (argc == 2 && std::wstring(argv[1]) == L"--wait") {
        Sleep(60000);
        return 0;
    }
    if (argc > 1) return capture_main(argc, argv);
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    const auto folder = fs::temp_directory_path() / (L"rayliminal test \u00fc " + std::to_wstring(GetCurrentProcessId()));
    fs::create_directories(folder);
    testInput();
    testPicture(folder);
    testShortcuts();
    testCleanup(folder);
    std::error_code error;
    fs::remove_all(folder, error);
    return passed ? 0 : 1;
}
