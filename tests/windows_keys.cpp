// Runs on Windows only. Each key sent to an app must arrive there exactly once.
#define wmain capture_main
#include "../windows_bridge/desktop_capture.cpp"
#undef wmain

int main() {
    HWND edit = CreateWindowExW(0, L"EDIT", L"", ES_MULTILINE | ES_WANTRETURN, 0, 0, 200, 100,
                                nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    if (!edit) return 2;
    PanelInput input;
    input.keyboard = edit;
    input.key('a', true);
    input.key(VK_RETURN, false);
    input.key('b', true);
    input.key('c', true);
    input.key('d', true);
    input.key(VK_BACK, false);
    input.key(VK_TAB, false);
    input.key('e', true);
    MSG message;
    while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
        // The usual message loop of a Windows app.
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    wchar_t text[64]{};
    GetWindowTextW(edit, text, 64);
    const bool passed = std::wstring(text) == L"a\r\nbc\te";
    std::cout << "Windows keys: " << (passed ? "passed" : "failed, got");
    if (!passed) for (const wchar_t *c = text; *c; ++c) std::cout << ' ' << static_cast<unsigned>(*c);
    std::cout << '\n';
    return passed ? 0 : 1;
}
