// Runs on Windows only. Each key sent to an app must arrive there exactly once and in order.
#define wmain capture_main
#include "../windows_bridge/desktop_capture.cpp"
#undef wmain

int main() {
    HWND edit = CreateWindowExW(0, L"EDIT", L"", ES_MULTILINE | ES_WANTRETURN, 0, 0, 200, 100,
                                nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    if (!edit) return 2;
    PanelInput input;
    input.keyboard = edit;
    const auto folder = fs::temp_directory_path() / ("rayliminal-keys-" + std::to_string(GetCurrentProcessId()));
    fs::create_directories(folder);
    int number = 10;
    for (const char *key : {"97 1", "13 0", "98 1", "99 1", "100 1", "8 0", "9 0", "101 1"}) {
        std::ofstream(folder / (std::to_string(number++) + ".request")) << "key " << key;
    }
    const RECT area{0, 0, 200, 100};
    unsigned width = 0, height = 0;
    for (int round = 0; round < 10; ++round) {
        input.consume(folder, area, width, height);
        MSG message;
        while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
            // The usual message loop of a Windows app.
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
    }
    const bool handled = fs::is_empty(folder);
    fs::remove_all(folder);
    wchar_t text[64]{};
    GetWindowTextW(edit, text, 64);
    const bool passed = handled && std::wstring(text) == L"a\r\nbc\te";
    std::cout << "Windows keys: " << (passed ? "passed" : "failed, got");
    if (!passed) for (const wchar_t *c = text; *c; ++c) std::cout << ' ' << static_cast<unsigned>(*c);
    std::cout << '\n';
    return passed ? 0 : 1;
}
