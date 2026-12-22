// Exercise the real Win32 dialog and the viewer's system-menu entry without activating the user's desktop.
#include <windows.h>
#include <commctrl.h>
#include <oleacc.h>
#include <wrl/client.h>
#include "boo/results_card.hpp"
#include "../../src/app/results_dialog_ids.h"

#include <algorithm>
#include <chrono>
#include <cwctype>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>

namespace {
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;
void require(bool condition, const char* description) {
    if (!condition) throw std::runtime_error(description);
}
template<class F> bool until(std::chrono::milliseconds duration, F condition) {
    const auto end = Clock::now() + duration;
    do {
        if (condition()) return true;
        Sleep(10);
    } while (Clock::now() < end);
    return false;
}
struct Viewer {
    PROCESS_INFORMATION pi{};
    ~Viewer() {
        if (pi.hProcess) {
            if (WaitForSingleObject(pi.hProcess, 0) == WAIT_TIMEOUT) {
                TerminateProcess(pi.hProcess, 1);
                WaitForSingleObject(pi.hProcess, 2000);
            }
            CloseHandle(pi.hProcess);
            CloseHandle(pi.hThread);
        }
    }
};
struct Search { DWORD pid; const wchar_t* name; HWND owner{}, result{}; };
BOOL CALLBACK findWindow(HWND wnd, LPARAM data) {
    auto& s = *reinterpret_cast<Search*>(data);
    wchar_t cls[96]{};
    DWORD pid{};
    GetWindowThreadProcessId(wnd, &pid);
    if (pid == s.pid && GetClassNameW(wnd, cls, 96) && std::wstring_view(cls) == s.name && IsWindowVisible(wnd) &&
        (!s.owner || s.owner == GetWindow(wnd, GW_OWNER))) {
        s.result = wnd;
        return FALSE;
    }
    return TRUE;
}
HWND find(HDESK desktop, DWORD pid, const wchar_t* cls, HWND owner = nullptr) {
    Search s{pid, cls, owner};
    EnumDesktopWindows(desktop, findWindow, reinterpret_cast<LPARAM>(&s));
    return s.result;
}
std::wstring textOf(HWND control) {
    if (!control) return {};
    wchar_t buffer[8192]{};
    DWORD_PTR length{};
    if (!SendMessageTimeoutW(control, WM_GETTEXT, std::size(buffer), reinterpret_cast<LPARAM>(buffer),
                             SMTO_ABORTIFHUNG, 200, &length)) return {};
    return std::wstring(buffer, length);
}
HWND focused(HWND dialog) {
    GUITHREADINFO state{sizeof(state)};
    if (!GetGUIThreadInfo(GetWindowThreadProcessId(dialog, nullptr), &state)) return nullptr;
    return state.hwndFocus;
}
void key(HWND target, WPARAM keyCode) {
    require(target && PostMessageW(target, WM_KEYDOWN, keyCode, 1) && PostMessageW(target, WM_KEYUP, keyCode, 0xC0000001),
            "Could not post keyboard command to private desktop window");
}
std::vector<std::wstring> readRows(HWND dialog) {
    const HWND table=GetDlgItem(dialog,IDC_RESULTS_TABLE);
    const HWND header=reinterpret_cast<HWND>(SendMessageW(table,LVM_GETHEADER,0,0));
    require(IsWindowVisible(table) && focused(dialog)==table && header &&
        SendMessageW(header,HDM_GETITEMCOUNT,0,0)==3, "Keyboard-accessible three-column table missing");
    Microsoft::WRL::ComPtr<IAccessible> headerAccessibility;
    require(SUCCEEDED(AccessibleObjectFromWindow(header,static_cast<DWORD>(OBJID_CLIENT),IID_PPV_ARGS(&headerAccessibility))),
            "Column headers have no accessibility provider");
    for (const auto& [childId,heading] : {std::pair{1,L"Measurement"},std::pair{2,L"This run"},std::pair{3,L"RTX 5080 reference"}}) {
        VARIANT child{};
        child.vt=VT_I4;
        child.lVal=childId;
        BSTR name{};
        const bool matches=SUCCEEDED(headerAccessibility->get_accName(child,&name)) && name &&
            std::wstring_view(name,SysStringLen(name)).find(heading)!=std::wstring_view::npos;
        SysFreeString(name);
        require(matches,"Screen reader did not receive the expected column heading");
    }
    const int count=static_cast<int>(SendMessageW(table,LVM_GETITEMCOUNT,0,0));
    require(count>10 && count<100, "Incomplete benchmark table");
    std::vector<std::wstring> rows;
    for (int i=0;i<count;++i) {
        if (i) key(table,VK_DOWN);
        std::wstring row;
        require(until(1s,[&] {
            row=textOf(GetDlgItem(dialog,IDC_RESULTS_BODY));
            return !row.empty() && (rows.empty() || rows.back()!=row);
        }), "Arrow key did not expose the next row");
        require(row.find(L"\r\nThis run  —  ")!=row.npos && row.find(L"\r\nRTX 5080 reference  —  ")!=row.npos,
            "Expanded row lacks one of its accessible column headings");
        rows.push_back(std::move(row));
    }
    return rows;
}
void openDetails(HWND dialog) {
    require(IsWindowVisible(GetDlgItem(dialog,IDC_RESULTS_DETAILS)) &&
            !IsWindowVisible(GetDlgItem(dialog,IDC_RESULTS_TABLE)), "Details did not start collapsed");
    const auto button = GetDlgItem(dialog,IDC_RESULTS_DETAILS);
    require(PostMessageW(dialog,WM_COMMAND,IDC_RESULTS_DETAILS,reinterpret_cast<LPARAM>(button)) != FALSE,
            "Could not expand details");
    require(until(2s,[&] { return IsWindowVisible(GetDlgItem(dialog,IDC_RESULTS_TABLE)); }), "Details did not expand");
    PostMessageW(dialog,WM_NEXTDLGCTL,reinterpret_cast<WPARAM>(GetDlgItem(dialog,IDC_RESULTS_TABLE)),TRUE);
    require(until(1s,[&] { return focused(dialog)==GetDlgItem(dialog,IDC_RESULTS_TABLE); }), "Table did not receive focus");
}

UINT benchmarkMenu(HWND film) {
    const auto menu = GetSystemMenu(film, FALSE);
    for (int i = 0; i < GetMenuItemCount(menu); ++i) {
        wchar_t label[256]{};
        if (GetMenuStringW(menu, i, label, 256, MF_BYPOSITION) && std::wstring_view(label).find(L"Ctrl+B") != std::wstring_view::npos)
            return GetMenuItemID(menu, i);
    }
    return 0;
}
void run(HDESK desktop, const std::wstring& desktopName, const std::filesystem::path& exe, bool warp) {
    Viewer viewer;
    STARTUPINFOW si{sizeof(si)};
    si.dwFlags = STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_SHOWNORMAL;
    std::wstring assigned = desktopName;
    si.lpDesktop = assigned.data();
    std::wstring args = L"\"" + exe.wstring() + L"\" --no-activate --mute --windowed --preset safe --lang en-US --disable-npu --disable-rt --force-silent-clock";
    const auto log = exe.parent_path() / (warp ? L"results-dialog-warp.log" : L"results-dialog-hardware.log");
    args += L" --log-file \"" + log.wstring() + L"\"";
    if (warp) args += L" --force-warp";
    else args += L" --legacy-m0-visual"; // Keep viewer startup independent of full-film shader-cache warmth.
    require(CreateProcessW(exe.c_str(), args.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr,
                           exe.parent_path().c_str(), &si, &viewer.pi) != FALSE, "Could not start viewer on private desktop");
    HWND film{}, dialog{};
    require(until(25s, [&] {
        film = find(desktop, viewer.pi.dwProcessId, L"BooSahSahGlassOrchidWindowClass");
        return film && benchmarkMenu(film);
    }), "Film window with benchmark menu did not initialize");
    // The first GPU memory observation precedes admission in the live viewer.
    require(until(25s,[&]{
        std::ifstream input(log);
        for (std::string line; std::getline(input,line); ) if (line.find("Start-up checksums")!=line.npos) return true;
        return false;
    }), "Viewer did not finish its first presentation");
    const HWND initialFocus = focused(film);
    require(initialFocus != film, "No-activate viewer took focus during startup");
    auto open = [&] {
        require(PostMessageW(film, WM_SYSCOMMAND, benchmarkMenu(film), 0) != FALSE, "Could not select benchmark menu command");
        require(until(25s, [&] {
            dialog = find(desktop, viewer.pi.dwProcessId, L"#32770");
            return dialog && GetDlgItem(dialog, IDC_RESULTS_RASTER) && !IsWindowEnabled(film);
        }), "Benchmark selector did not open modally");
    };
    open();
    auto control = [&](int id) { return GetDlgItem(dialog, id); };
    require(textOf(control(IDC_RESULTS_TITLE)) == L"Choose a test", "Missing selector heading");
    const auto rasterDescription = textOf(control(IDC_RESULTS_RASTER_DESC));
    const auto pathDescription = textOf(control(IDC_RESULTS_PT_DESC));
    const auto dlssDescription = textOf(control(IDC_RESULTS_DLSS_DESC));
    require(!rasterDescription.empty() && !pathDescription.empty() && !dlssDescription.empty() &&
            !textOf(control(IDC_RESULTS_RENDER_DESC)).empty(), "Missing test descriptions");
    // MapDialogRect reads the dialog's private data and must not be called on another process's dialog.
    // A standard button is about 75 x 23 px at 96 DPI; allow up to twice the standard height.
    RECT button{};
    const UINT dpi = GetDpiForWindow(dialog) ? GetDpiForWindow(dialog) : 96u;
    require(GetWindowRect(control(IDOK), &button) != FALSE, "Could not measure Run button");
    require(button.right-button.left >= MulDiv(50, static_cast<int>(dpi), 96) &&
            button.bottom-button.top <= MulDiv(46, static_cast<int>(dpi), 96),
            ("Run button is not a compact standard-height button: " + std::to_string(button.right-button.left) + "x" +
             std::to_string(button.bottom-button.top) + " at " + std::to_string(dpi) + " DPI").c_str());
    const bool raster = IsWindowEnabled(control(IDC_RESULTS_RASTER)) != FALSE;
    if (warp || !raster) {
        require(!IsWindowEnabled(control(IDC_RESULTS_RASTER)) && !IsWindowEnabled(control(IDC_RESULTS_PT)) &&
                !IsWindowEnabled(control(IDC_RESULTS_DLSS)), "Software test controls accepted input");
        if (warp) require(rasterDescription.find(L"requires a hardware GPU") != rasterDescription.npos,
                          "Wrong WARP reason");
        require(focused(dialog) == control(IDOK), "Results button did not receive focus when no option is available");
        key(focused(dialog), VK_RETURN);
    } else {
        require(focused(dialog) == control(IDC_RESULTS_RASTER), "Enabled raster choice did not receive focus");
        // Verify all five chooser radios belong to one mutually exclusive radio group
        // (regression test for LTEXT WS_GROUP splitting the group and leaving Raster checked).
        const int allRadios[] = {IDC_RESULTS_RASTER, IDC_RESULTS_PT, IDC_RESULTS_DLSS, IDC_RESULTS_RENDER_TEST, IDC_RESULTS_FILM_TOUR};
        auto assertOnlyChecked = [&](int expectedId, const char* context) {
            for (int id : allRadios) {
                const LRESULT st = SendMessageW(control(id), BM_GETCHECK, 0, 0);
                if (id == expectedId) require(st == BST_CHECKED, context);
                else require(st == BST_UNCHECKED, context);
            }
        };
        assertOnlyChecked(IDC_RESULTS_RASTER, "Initial chooser did not check only Raster");
        for (int id : {IDC_RESULTS_RENDER_TEST, IDC_RESULTS_FILM_TOUR, IDC_RESULTS_RASTER}) {
            if (!IsWindowEnabled(control(id))) continue;
            SendMessageW(control(id), BM_CLICK, 0, 0);
            assertOnlyChecked(id, "Clicking a benchmark radio button did not uncheck the previous choice");
        }
        require(focused(dialog) == control(IDC_RESULTS_RASTER), "Re-selecting Raster did not return focus to Raster");
        key(focused(dialog), VK_TAB);
        require(until(1s, [&] { return focused(dialog) != control(IDC_RESULTS_RASTER); }), "Tab did not leave test choices");
        for (int i=0; i<4 && focused(dialog)!=control(IDOK); ++i) {
            auto previous = focused(dialog);
            key(previous, VK_TAB);
            require(until(1s, [&] { return focused(dialog)!=previous; }), "Tab did not advance");
        }
        require(focused(dialog)==control(IDOK), "Run is missing from tab order");
        key(focused(dialog), VK_RETURN);
        require(until(2s, [&] { return textOf(control(IDCANCEL)) == L"Cancel" && focused(dialog) == control(IDCANCEL); }),
                "Cancellation inaccessible on progress page");
        wchar_t progressClass[32]{};
        require(IsWindowVisible(control(IDC_RESULTS_PROGRESS)) &&
                GetClassNameW(control(IDC_RESULTS_PROGRESS), progressClass, std::size(progressClass)) &&
                std::wstring_view(progressClass) == PROGRESS_CLASSW &&
                IsWindowVisible(control(IDC_RESULTS_STAGE)) && IsWindowVisible(control(IDC_RESULTS_ELAPSED)) &&
                !IsWindowVisible(control(IDC_RESULTS_BODY)), "Compact progress controls missing");
        key(focused(dialog), VK_ESCAPE);
    }
    require(until(2s, [&] { return IsWindowVisible(control(IDC_RESULTS_DETAILS)); }),
        "Native result card did not appear");
    openDetails(dialog);
    std::wstring card;
    for (const auto& row : readRows(dialog)) card+=row+L"\n";
    const std::wstring expectedProtocol = L"RC" + std::to_wstring(boo::kBenchmarkProtocol);
    require(card.find(L"0 / 180") != card.npos && card.find(L"Typical GPU frame (ms)\r\nThis run  —  Unavailable") != card.npos &&
            card.find(L"Worst GPU frame (ms)\r\nThis run  —  Unavailable") != card.npos && card.find(expectedProtocol) != card.npos,
            "Missing score-free card fields");
    require(card.find(raster ? L"Cancelled" : L"Unavailable") != card.npos, "Wrong outcome on card");
    require(textOf(control(IDCANCEL)) == L"Back to film" && focused(dialog) == control(IDC_RESULTS_TABLE), "Card navigation inaccessible");
    require(PostMessageW(dialog,WM_COMMAND,IDC_RESULTS_REPORT,reinterpret_cast<LPARAM>(control(IDC_RESULTS_REPORT))) != FALSE,
            "Could not activate report confirmation");
    HWND confirmation{};
    require(until(2s, [&] {
        confirmation = find(desktop, viewer.pi.dwProcessId, L"#32770", dialog);
        return confirmation && GetDlgItem(confirmation,IDNO) && !IsWindowEnabled(dialog);
    }), "Report action omitted confirmation");
    require(focused(confirmation) == GetDlgItem(confirmation,IDNO), "Public reporting must default to No");
    require(PostMessageW(confirmation,WM_COMMAND,IDNO,0) != FALSE &&
            until(2s, [&] { return !IsWindow(confirmation) && IsWindowEnabled(dialog); }),
            "Declining public reporting did not return to the result");
    key(focused(dialog), VK_ESCAPE);
    require(until(2s, [&] { return !IsWindow(dialog) && IsWindowEnabled(film); }), "Escape failed to restore film window");
    if (initialFocus) require(until(1s, [&] { return focused(film) == initialFocus; }), "Film focus was not restored");
    // A second entry demonstrates that the film owner is processing commands again.
    open();
    key(focused(dialog), VK_ESCAPE);
    require(until(2s, [&] { return !IsWindow(dialog) && IsWindowEnabled(film); }), "Back did not restore owner");
    require(PostMessageW(film, WM_CLOSE, 0, 0) != FALSE, "Could not close viewer");
    require(WaitForSingleObject(viewer.pi.hProcess, 8000) == WAIT_OBJECT_0, "Viewer did not close after test");
    DWORD code{};
    require(GetExitCodeProcess(viewer.pi.hProcess,&code) && code==0, "Viewer exited unsuccessfully");
    std::cout << (warp ? "WARP" : "Default adapter") << (raster ? " cancellation" : " unavailable-mode")
        << " dialog passed on unshown desktop\n";
}

struct ChildById { int id; HWND window{}; };
BOOL CALLBACK matchId(HWND child, LPARAM data) {
    auto& target = *reinterpret_cast<ChildById*>(data);
    if (GetDlgCtrlID(child) != target.id) return TRUE;
    target.window = child;
    return FALSE;
}
HWND byId(HWND parent, int id) {
    ChildById target{id};
    EnumChildWindows(parent, matchId, reinterpret_cast<LPARAM>(&target));
    return target.window;
}

void testResetSave(HDESK desktop, DWORD pid, HWND dialog, const std::wstring& card) {
    const auto scratch = std::filesystem::temp_directory_path() /
        (L"BooResetCard-" + std::to_wstring(GetCurrentProcessId()) + L"-" + std::to_wstring(GetTickCount64()));
    require(std::filesystem::create_directory(scratch), "Could not create private test destination");
    const auto txt = scratch / L"results.txt", png = scratch / L"results.png";
    struct Cleanup {
        const std::filesystem::path& txt, &png, &scratch;
        ~Cleanup() { DeleteFileW(txt.c_str()); DeleteFileW(png.c_str()); RemoveDirectoryW(scratch.c_str()); }
    } cleanup{txt,png,scratch};
    auto openPicker = [&](int id, const wchar_t* title) {
        HWND picker{};
        const auto save = GetDlgItem(dialog,id);
        require(until(2s,[&] { return IsWindowVisible(save) && IsWindowEnabled(save); }), "Save is unavailable after device reset");
        require(PostMessageW(dialog,WM_COMMAND,id,reinterpret_cast<LPARAM>(save)) != FALSE, "Could not activate Save");
        require(until(6s,[&] {
            picker = find(desktop,pid,L"#32770",dialog);
            return picker && textOf(picker) == title && GetDlgItem(picker,IDOK);
        }), "Save As picker did not open after reset");
        return picker;
    };
    auto picker = openPicker(IDC_RESULTS_SAVE,L"Save picture…");
    PostMessageW(picker,WM_COMMAND,IDCANCEL,0);
    require(until(3s,[&] { return !IsWindow(picker) && IsWindowEnabled(GetDlgItem(dialog,IDC_RESULTS_SAVE)); }) &&
        std::filesystem::is_empty(scratch), "Cancelled Save As wrote a file or prevented another save");
    auto save = [&](int id, const wchar_t* title, const std::filesystem::path& destination, const wchar_t* message) {
        const auto picker = openPicker(id,title);
        HWND edit{};
        const bool foundEdit = until(3s,[&] {
            edit = byId(picker,0x0480);
            const auto combo = byId(picker,0x047c);
            if (!edit && combo) edit = byId(combo,0x03e9);
            if (!edit && combo) {
                const auto inner = FindWindowExW(combo,nullptr,L"ComboBox",nullptr);
                if (inner) edit = FindWindowExW(inner,nullptr,L"Edit",nullptr);
            }
            if (!edit) {
                // Windows 11 Save As: the file name is an Edit (1001) inside a plain ComboBox, with no
                // ComboBoxEx32 (1148) around it. A toolbar also uses 1001, so match the class and parent too.
                struct Find { HWND found{}; } f;
                EnumChildWindows(picker, [](HWND h, LPARAM l) -> BOOL {
                    wchar_t cls[32]{}, parentCls[32]{};
                    if (GetDlgCtrlID(h) == 0x03e9 && IsWindowVisible(h) && GetClassNameW(h, cls, 32) &&
                        std::wstring_view(cls) == L"Edit" && GetClassNameW(GetParent(h), parentCls, 32) &&
                        std::wstring_view(parentCls) == L"ComboBox") {
                        reinterpret_cast<Find*>(l)->found = h;
                        return FALSE;
                    }
                    return TRUE; }, reinterpret_cast<LPARAM>(&f));
                edit = f.found;
            }
            wchar_t cls[32]{};
            return edit && GetClassNameW(edit,cls,32) && std::wstring_view(cls)==L"Edit";
        });
        require(foundEdit, "Could not locate the file name edit; destination left untouched");
        const auto file = destination.wstring();
        DWORD_PTR result{};
        // Replace the selection, as typing does, so the dialog is notified of the new name.
        // Some Windows builds ignore WM_SETTEXT here and save the suggested name instead.
        require(SendMessageTimeoutW(edit,EM_SETSEL,0,-1,SMTO_ABORTIFHUNG,500,&result) &&
            SendMessageTimeoutW(edit,EM_REPLACESEL,FALSE,reinterpret_cast<LPARAM>(file.c_str()),SMTO_ABORTIFHUNG,500,&result) &&
            textOf(edit)==file, "Could not verify the selected file");
        require(PostMessageW(picker,WM_COMMAND,IDOK,reinterpret_cast<LPARAM>(GetDlgItem(picker,IDOK))) != FALSE,
            "Could not accept verified file");
        HWND acknowledgement{};
        const bool confirmed = until(8s,[&] {
            acknowledgement = find(desktop,pid,L"#32770",dialog);
            return !IsWindow(picker) && acknowledgement && textOf(GetDlgItem(acknowledgement,65535))==message &&
                std::filesystem::is_regular_file(destination);
        });
        if (!confirmed) {
            // Say which condition failed: the CI runner cannot be inspected by hand.
            auto narrow = [](const std::wstring& value) {
                const int size = WideCharToMultiByte(CP_UTF8,0,value.data(),static_cast<int>(value.size()),nullptr,0,nullptr,nullptr);
                std::string out(static_cast<size_t>(size),'\0');
                WideCharToMultiByte(CP_UTF8,0,value.data(),static_cast<int>(value.size()),out.data(),size,nullptr,nullptr);
                return out;
            };
            std::cerr << "Save As state: pickerOpen=" << (IsWindow(picker) != FALSE)
                << " fileExists=" << std::filesystem::is_regular_file(destination)
                << " wanted=" << narrow(file) << "\n";
            for (const HWND owner : {dialog, picker}) {
                const auto popup = find(desktop,pid,L"#32770",owner);
                if (!popup) continue;
                std::cerr << "  window owned by " << (owner == dialog ? "results dialog" : "picker") << ": "
                    << narrow(textOf(popup)) << " / " << narrow(textOf(GetDlgItem(popup,65535))) << "\n";
            }
            for (const auto& entry : std::filesystem::directory_iterator(scratch))
                std::cerr << "  in folder: " << narrow(entry.path().filename().wstring()) << "\n";
        }
        require(confirmed, "Save As did not confirm the selected file");
        require(PostMessageW(acknowledgement,WM_CLOSE,0,0) && until(2s,[&] { return !IsWindow(acknowledgement) && IsWindowEnabled(dialog); }),
            "Save confirmation did not close");
    };
    save(IDC_RESULTS_SAVE_TEXT,L"Save text…",txt,L"Text saved.");
    require(!std::filesystem::exists(png), "Saving text also wrote a picture");
    std::ifstream stream(txt,std::ios::binary);
    std::string content{std::istreambuf_iterator<char>(stream),std::istreambuf_iterator<char>()};
    const int count = WideCharToMultiByte(CP_UTF8,WC_ERR_INVALID_CHARS,card.data(),static_cast<int>(card.size()),nullptr,0,nullptr,nullptr);
    std::string expected(count,'\0');
    require(count>0 && WideCharToMultiByte(CP_UTF8,WC_ERR_INVALID_CHARS,card.data(),static_cast<int>(card.size()),
        expected.data(),count,nullptr,nullptr)==count && expected==content, "Saved reset text differs from native card");
    save(IDC_RESULTS_SAVE,L"Save picture…",png,L"Picture saved.");
    require(std::filesystem::file_size(png)>100, "Reset result PNG is empty");
}

void testFixtureCard(HDESK desktop,std::wstring name,const std::filesystem::path& exe,bool stalled,bool comparison=false) {
    Viewer viewer;
    STARTUPINFOW si{sizeof(si)};
    si.lpDesktop = name.data();
    auto args = L"\"" + exe.wstring() + L"\" --no-activate --mute" + (stalled ? L" --stall-cleanup" : L"");
    if (comparison) args+=L" --comparison";
    if (!stalled && !comparison) args+=L" --notify-reset-exit";
    require(CreateProcessW(exe.c_str(),args.data(),nullptr,nullptr,FALSE,CREATE_NO_WINDOW,nullptr,exe.parent_path().c_str(),&si,&viewer.pi),
        "Could not launch reset fixture");
    HWND dialog{};
    require(until(4s,[&] {
        dialog = find(desktop,viewer.pi.dwProcessId,L"#32770");
        return dialog && IsWindowVisible(GetDlgItem(dialog,IDC_RESULTS_RASTER));
    }), "Reset fixture selector did not open");
    PostMessageW(dialog,WM_COMMAND,IDOK,0);
    if (comparison) {
        require(until(3s,[&]{return IsWindowVisible(GetDlgItem(dialog,IDC_RESULTS_DETAILS));}),"Completed comparison did not open");
        openDetails(dialog);
        // Live handheld layout verification: shrink expanded Results Card to a 1280x720 @ 150% DPI
        // equivalent work-area height (405 DIP client height, scaled by the live 600-DIP client width
        // so it is accurate across 100%/150%/175%/200% displays) and assert every visible footer button
        // stays strictly inside the live dialog client rect.
        {
            RECT curWin{}, curClient{};
            require(GetWindowRect(dialog, &curWin) != FALSE && GetClientRect(dialog, &curClient) != FALSE,
                    "Could not measure expanded ResultsDialog");
            const int curW = curWin.right - curWin.left;
            const int curClientW = (std::max)(1, static_cast<int>(curClient.right - curClient.left));
            const int curClientH = (std::max)(1, static_cast<int>(curClient.bottom - curClient.top));
            const int frameH = (curWin.bottom - curWin.top) - curClientH;
            const int handheldClientH = (std::max)(405, MulDiv(405, curClientW, 600));
            const int handheldH = handheldClientH + frameH;
            SetWindowPos(dialog, nullptr, curWin.left, curWin.top, curW, handheldH, SWP_NOZORDER | SWP_NOACTIVATE);
            std::string clipDiag;
            const bool fitOk = until(2s, [&] {
                RECT client{};
                if (!GetClientRect(dialog, &client)) return false;
                // Explicitly confirm the requested short handheld client height actually took effect.
                if (client.bottom > handheldClientH + 2 || client.bottom < handheldClientH - 2) {
                    clipDiag = "resize did not take effect: wanted clientH=" + std::to_string(handheldClientH) +
                               " got=" + std::to_string(client.bottom);
                    return false;
                }
                for (int id : {IDC_RESULTS_DETAILS, IDC_RESULTS_SAVE, IDC_RESULTS_SAVE_TEXT, IDC_RESULTS_REPORT, IDCANCEL}) {
                    HWND btn = GetDlgItem(dialog, id);
                    if (!btn || !IsWindowVisible(btn)) continue;
                    RECT br{};
                    if (!GetWindowRect(btn, &br)) return false;
                    MapWindowPoints(nullptr, dialog, reinterpret_cast<POINT*>(&br), 2);
                    if (br.top < 0 || br.bottom > client.bottom || br.left < 0 || br.right > client.right) {
                        clipDiag = "hH=" + std::to_string(handheldH) +
                            " client=" + std::to_string(client.right) + "x" + std::to_string(client.bottom) +
                            " id=" + std::to_string(id) + " br=(" + std::to_string(br.left) + "," +
                            std::to_string(br.top) + "," + std::to_string(br.right) + "," + std::to_string(br.bottom) + ")";
                        return false;
                    }
                }
                return true;
            });
            require(fitOk, ("Expanded Results Card clipped a footer button at short handheld height (405 DIP client): " + clipDiag).c_str());
        }
        const auto rows=readRows(dialog);
        require(rows[0].starts_with(L"Typical GPU frame (ms)\r\nThis run  —  9.4") &&
            rows[1].starts_with(L"Worst GPU frame (ms)\r\nThis run  —  11.6"),"Typical and worst values are misaligned");
        for (int i=0;i<2;++i) {
            const auto index=rows[i].rfind(L"  —  ");
            require(index!=rows[i].npos && index+5<rows[i].size() && iswdigit(rows[i][index+5]),
                "Measured reference timing did not appear beside this run");
        }
        const auto hasHardwareRow=[&](std::wstring_view prefix,std::wstring_view status) {
            return std::any_of(rows.begin(),rows.end(),[&](const auto& row) {
                const auto reference=row.find(L"\r\nRTX 5080 reference");
                return row.starts_with(prefix) && row.substr(0,reference).find(status)!=row.npos;
            });
        };
        require(hasHardwareRow(L"CPU\r\nThis run  —  AMD",L"Scripted"),
            "Completed native table omitted CPU model or verified scripted work");
        require(hasHardwareRow(L"NPU\r\nThis run  —  AMD",L"Off by preset"),
            "Completed native table omitted NPU model or preset state");
        require(textOf(GetDlgItem(dialog,IDCANCEL))==L"Back to film","Completed result did not offer Back");
        PostMessageW(dialog,WM_COMMAND,IDCANCEL,0);
        DWORD code{};
        require(WaitForSingleObject(viewer.pi.hProcess,1800)==WAIT_OBJECT_0 && GetExitCodeProcess(viewer.pi.hProcess,&code) && code==0,
            "Completed result incorrectly requested session exit");
        std::cout << "Completed synthetic run with measured reference displayed side by side\n";
        return;
    }
    if (stalled) {
        require(until(1s,[&]{return textOf(GetDlgItem(dialog,IDC_RESULTS_STAGE))==L"Finishing" ||
            textOf(GetDlgItem(dialog,IDCANCEL))==L"Close";}), "Failed teardown never reached viewer");
        if (textOf(GetDlgItem(dialog,IDCANCEL))!=L"Close") key(focused(dialog),VK_ESCAPE);
    }
    require(until(3s,[&]{return textOf(GetDlgItem(dialog,IDCANCEL))==L"Close";}), "Reset incorrectly allowed returning to the film");
    boo::BenchmarkSnapshot snapshot{};
    snapshot.stage=boo::BenchmarkStage::Finished;
    snapshot.reason=boo::BenchmarkReason::GraphicsReset;
    snapshot.outcome=boo::ResultsOutcome::Interrupted;
    snapshot.warmupCount=30;
    snapshot.measuredCount=9;
    boo::ResultsDialogContext context;
    context.hardware={boo::ResultsCpuModel::IntelCoreUltra9_275HX,boo::ResultsNpuModel::IntelAiBoost};
    const auto expected=boo::makeResultsCard(context,snapshot);
    openDetails(dialog);
    const auto rows=readRows(dialog);
    require(rows.size()==expected.rows.size() && textOf(GetDlgItem(dialog,IDC_RESULTS_NOTE))==expected.note,"Reset table metadata differs from export");
    for (size_t i=0;i<rows.size();++i) {
        const auto& row=expected.rows[i];
        require(rows[i]==row.label+L"\r\n"+expected.headings[1]+L"  —  "+row.values[0].text+
            L"\r\n"+expected.headings[2]+L"  —  "+row.values[1].text,"Reset table cell differs from export");
    }
    struct ExitNotice {
        HANDLE event{};
        ~ExitNotice() { if (event) CloseHandle(event); }
    } notice;
    if (!stalled) {
        const auto eventName = L"Local\\BooResetExit_" + std::to_wstring(viewer.pi.dwProcessId);
        notice.event = CreateEventW(nullptr, TRUE, FALSE, eventName.c_str());
        require(notice.event != nullptr, "Could not create reset exit event");
        testResetSave(desktop,viewer.pi.dwProcessId,dialog,boo::resultsCardText(expected));
    }
    require(PostMessageW(dialog,WM_COMMAND,IDCANCEL,0) != FALSE, "Could not post Close to reset dialog");
    // Save As loads shell components that can outlive the dialog. Measure the
    // close-viewer decision directly, then bound process cleanup separately.
    // The stalled-worker case still requires full process exit within 1.8 s.
    if (notice.event) {
        require(WaitForSingleObject(notice.event, 1800) == WAIT_OBJECT_0 && !IsWindow(dialog),
                "Reset dialog did not close and request session exit within 1.8 s");
    }
    DWORD code{};
    require(WaitForSingleObject(viewer.pi.hProcess, stalled ? 1800 : 8000) == WAIT_OBJECT_0,
            "Reset fixture did not exit within the cleanup deadline");
    require(GetExitCodeProcess(viewer.pi.hProcess,&code) != FALSE, "Could not read reset exit code");
    if (code) std::cerr << "Reset fixture exit code " << code << '\n';
    require(code == 0, "Reset fixture returned a failure");
    std::cout << (stalled ? "Cancel during failed teardown" : "Save and close after reported reset") << " passed\n";
}

void testGamepadFixture(HDESK desktop, std::wstring name, const std::filesystem::path& exe, bool rtl) {
    Viewer viewer;
    STARTUPINFOW si{sizeof(si)};
    si.lpDesktop = name.data();
    auto args = L"\"" + exe.wstring() + L"\" --no-activate --mute " +
                (rtl ? L"--gamepad-smoke-rtl" : L"--gamepad-smoke");
    require(CreateProcessW(exe.c_str(), args.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr,
                           exe.parent_path().c_str(), &si, &viewer.pi),
            "Could not launch gamepad dialog fixture");
    HWND dialog{};
    require(until(4s, [&] {
        dialog = find(desktop, viewer.pi.dwProcessId, L"#32770");
        return dialog != nullptr;
    }), "Gamepad fixture dialog did not open");
    if (rtl) {
        require((GetWindowLongPtrW(dialog, GWL_EXSTYLE) & WS_EX_LAYOUTRTL) != 0,
                "RTL gamepad dialog did not enable WS_EX_LAYOUTRTL");
    }
    // Explicitly seed UISF_HIDEFOCUS before gamepad navigation so clearing it is genuinely exercised!
    SendMessageW(dialog, WM_CHANGEUISTATE, MAKEWPARAM(UIS_SET, UISF_HIDEFOCUS), 0);
    require((SendMessageW(dialog, WM_QUERYUISTATE, 0, 0) & UISF_HIDEFOCUS) != 0,
            "Could not seed UISF_HIDEFOCUS on ResultsDialog before gamepad navigation");
    // Verify gamepad navigation clears UISF_HIDEFOCUS so the focus ring is visible on real Win32 controls.
    require(until(4s, [&] {
        return IsWindow(dialog) && (SendMessageW(dialog, WM_QUERYUISTATE, 0, 0) & UISF_HIDEFOCUS) == 0;
    }), "Gamepad navigation did not clear UISF_HIDEFOCUS on ResultsDialog");
    // Verify the child dark confirmation modal opens (and mirrors under RTL) before being cancelled via B.
    HWND confirm{};
    require(until(6s, [&] {
        confirm = find(desktop, viewer.pi.dwProcessId, L"#32770", dialog);
        return confirm != nullptr;
    }), "Gamepad A on Report did not open child confirmation dialog");
    if (rtl) {
        require((GetWindowLongPtrW(confirm, GWL_EXSTYLE) & WS_EX_LAYOUTRTL) != 0,
                "RTL controller confirmation dialog did not enable WS_EX_LAYOUTRTL");
    }
    // Live confirmation dialog bounds verification: confirm window fits in rcWork and buttons fit inside client rect.
    {
        MONITORINFO mi{sizeof(mi)};
        RECT winRc{}, clientRc{};
        require(GetMonitorInfoW(MonitorFromWindow(confirm, MONITOR_DEFAULTTONEAREST), &mi) &&
                    GetWindowRect(confirm, &winRc) && GetClientRect(confirm, &clientRc),
                "Could not measure live confirmation dialog bounds");
        require(winRc.left >= mi.rcWork.left && winRc.top >= mi.rcWork.top &&
                    winRc.right <= mi.rcWork.right && winRc.bottom <= mi.rcWork.bottom,
                "Live confirmation dialog extended outside monitor work area");
        for (int id : {IDYES, IDCANCEL}) {
            HWND btn = GetDlgItem(confirm, id);
            if (!btn || !IsWindowVisible(btn)) continue;
            RECT br{};
            require(GetWindowRect(btn, &br) != FALSE, "Could not measure confirm button");
            MapWindowPoints(nullptr, confirm, reinterpret_cast<POINT*>(&br), 2);
            require(br.top >= 0 && br.bottom <= clientRc.bottom && br.left >= 0 && br.right <= clientRc.right,
                    "Confirmation dialog button clipped outside live client rect");
        }
    }
    // Assert that cancelling the child confirmation dialog leaves the parent Card open and enabled!
    require(until(4s, [&] {
        return !IsWindow(confirm) && IsWindow(dialog) && IsWindowEnabled(dialog);
    }), "Cancelling child confirmation dialog via B did not keep parent Results Card alive and enabled");
    DWORD code{};
    const DWORD waitRes = WaitForSingleObject(viewer.pi.hProcess, 8000);
    const BOOL gotCode = (waitRes == WAIT_OBJECT_0) ? GetExitCodeProcess(viewer.pi.hProcess, &code) : FALSE;
    require(waitRes == WAIT_OBJECT_0 && gotCode && code == 0,
            ("Gamepad timer-driven dialog navigation or held-B close suppression failed (rtl=" +
             std::to_string(rtl ? 1 : 0) + " wait=" + std::to_string(waitRes) +
             " code=" + std::to_string(code) + ")").c_str());
    std::cout << (rtl ? "RTL" : "LTR") << " fake-gamepad native ResultsDialog test passed\n";
}

void testSuspendAfterReset(HDESK desktop, std::wstring name, const std::filesystem::path& exe) {
    Viewer viewer;
    STARTUPINFOW si{sizeof(si)};
    si.lpDesktop = name.data();
    auto args = L"\"" + exe.wstring() + L"\" --no-activate --mute --suspend-after-reset";
    require(CreateProcessW(exe.c_str(), args.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr,
                           exe.parent_path().c_str(), &si, &viewer.pi),
            "Could not launch suspend-after-reset fixture");
    const std::wstring evName = L"Local\\BooSuspendResetReady_" + std::to_wstring(viewer.pi.dwProcessId);
    HANDLE resetReady = CreateEventW(nullptr, TRUE, FALSE, evName.c_str());
    require(resetReady != nullptr, "Could not create suspend synchronization event");
    struct EventGuard { HANDLE h; ~EventGuard() { if (h) CloseHandle(h); } } evGuard{resetReady};

    HWND dialog{};
    require(until(4s, [&] {
        dialog = find(desktop, viewer.pi.dwProcessId, L"#32770");
        return dialog && GetDlgItem(dialog, IDOK);
    }), "Suspend-after-reset dialog did not open");
    PostMessageW(dialog, WM_COMMAND, IDOK, 0);
    require(until(4s, [&] { return IsWindowVisible(GetDlgItem(dialog, IDC_RESULTS_PROGRESS)); }),
            "Suspend-after-reset fixture did not enter Progress");
    // Wait for the supervisor thread to store GraphicsReset into Shared::last while Progress timer (2000 ms)
    // is still pending (zero fixed sleeps or worker-side pipe races).
    require(WaitForSingleObject(resetReady, 4000) == WAIT_OBJECT_0,
            "Suspend-after-reset supervisor did not acknowledge GraphicsReset storage");
    // Explicitly assert Progress is STILL active (normal timer did NOT already handle the reset!).
    require(IsWindowVisible(GetDlgItem(dialog, IDC_RESULTS_PROGRESS)) &&
                !IsWindowVisible(GetDlgItem(dialog, IDC_RESULTS_DETAILS)),
            "Progress page closed before WM_POWERBROADCAST(PBT_APMSUSPEND) could be tested");
    // Deliver WM_POWERBROADCAST(PBT_APMSUSPEND) synchronously while Progress is active with GraphicsReset stored:
    // suspend MUST IMMEDIATELY transition to the terminal Close card (no post-send wait loop that could let
    // the 2-second poll timer mask a broken suspend handler!).
    SendMessageW(dialog, WM_POWERBROADCAST, PBT_APMSUSPEND, 0);
    require(IsWindowVisible(GetDlgItem(dialog, IDC_RESULTS_DETAILS)) &&
                !IsWindowVisible(GetDlgItem(dialog, IDC_RESULTS_PROGRESS)) &&
                textOf(GetDlgItem(dialog, IDCANCEL)) == L"Close",
            "Synchronous PBT_APMSUSPEND did not immediately transition to terminal Close card");
    PostMessageW(dialog, WM_COMMAND, IDCANCEL, 0);
    DWORD code{};
    require(WaitForSingleObject(viewer.pi.hProcess, 3000) == WAIT_OBJECT_0 &&
                GetExitCodeProcess(viewer.pi.hProcess, &code) && code == 0,
            "Suspend after GraphicsReset erased terminal closeViewer shutdown requirement");
    std::cout << "Suspend after GraphicsReset preserved bounded viewer exit\n";
}

void testConfirmDialogOverflowScroll(HDESK desktop, std::wstring name, const std::filesystem::path& exe, bool rtl) {
    Viewer viewer;
    STARTUPINFOW si{sizeof(si)};
    si.lpDesktop = name.data();
    auto args = L"\"" + exe.wstring() + L"\" --no-activate --mute " +
                (rtl ? L"--confirm-scroll-smoke-rtl" : L"--confirm-scroll-smoke");
    require(CreateProcessW(exe.c_str(), args.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr,
                           exe.parent_path().c_str(), &si, &viewer.pi),
            "Could not launch confirm-scroll fixture");
    const std::wstring dpiEvName = L"Local\\BooConfirmDpiDone_" + std::to_wstring(viewer.pi.dwProcessId);
    const std::wstring scrollEvName = L"Local\\BooConfirmScrollDone_" + std::to_wstring(viewer.pi.dwProcessId);
    HANDLE dpiEv = CreateEventW(nullptr, TRUE, FALSE, dpiEvName.c_str());
    HANDLE scrollEv = CreateEventW(nullptr, TRUE, FALSE, scrollEvName.c_str());
    require(dpiEv != nullptr && scrollEv != nullptr, "Could not create confirm-scroll sync events");
    struct EvGuard { HANDLE a, b; ~EvGuard() { if (a) CloseHandle(a); if (b) CloseHandle(b); } } eg{dpiEv, scrollEv};

    HWND confirm{};
    require(until(4s, [&] {
        confirm = find(desktop, viewer.pi.dwProcessId, L"#32770");
        return confirm && GetDlgItem(confirm, 101) && GetDlgItem(confirm, IDCANCEL);
    }), "Confirm-scroll dialog did not open");

    // Capture pre-DPI font and button geometry so we prove WM_DPICHANGED actually reflowed font & layout.
    HWND edit = GetDlgItem(confirm, 101);
    HWND cancelBtn = GetDlgItem(confirm, IDCANCEL);
    HFONT fontBefore = reinterpret_cast<HFONT>(SendMessageW(edit, WM_GETFONT, 0, 0));
    LOGFONTW lfBefore{};
    RECT btnBefore{};
    require(fontBefore != nullptr && GetObjectW(fontBefore, sizeof(lfBefore), &lfBefore) != 0 &&
                GetWindowRect(cancelBtn, &btnBefore) != FALSE,
            "Could not measure pre-DPI confirm-scroll font and button geometry");

    // Deliver a live WM_DPICHANGED to a strictly different high DPI so font & layout must change.
    const UINT curDpi = GetDpiForWindow(confirm);
    const UINT targetDpi = (curDpi == 192u) ? 240u : 192u;
    RECT suggested{};
    GetWindowRect(confirm, &suggested);
    SendMessageW(confirm, WM_DPICHANGED, MAKEWPARAM(targetDpi, targetDpi), reinterpret_cast<LPARAM>(&suggested));

    HFONT fontAfter = reinterpret_cast<HFONT>(SendMessageW(edit, WM_GETFONT, 0, 0));
    LOGFONTW lfAfter{};
    RECT btnAfter{};
    require(fontAfter != nullptr && GetObjectW(fontAfter, sizeof(lfAfter), &lfAfter) != 0 &&
                GetWindowRect(cancelBtn, &btnAfter) != FALSE,
            "Could not measure post-DPI confirm-scroll font and button geometry");
    require(lfAfter.lfHeight != lfBefore.lfHeight &&
                (btnAfter.bottom - btnAfter.top) != (btnBefore.bottom - btnBefore.top),
            "WM_DPICHANGED did not reflow confirm dialog font height and button dimensions");

    MONITORINFO mi{sizeof(mi)};
    RECT winRc{}, clientRc{};
    require(GetMonitorInfoW(MonitorFromWindow(confirm, MONITOR_DEFAULTTONEAREST), &mi) &&
                GetWindowRect(confirm, &winRc) && GetClientRect(confirm, &clientRc),
            "Could not measure confirm-scroll dialog after WM_DPICHANGED");
    require(winRc.left >= mi.rcWork.left && winRc.top >= mi.rcWork.top &&
                winRc.right <= mi.rcWork.right && winRc.bottom <= mi.rcWork.bottom,
            "Confirm-scroll dialog extended outside monitor work area after WM_DPICHANGED");
    const LRESULT lineCount = SendMessageW(edit, EM_GETLINECOUNT, 0, 0);
    const LRESULT firstBefore = SendMessageW(edit, EM_GETFIRSTVISIBLELINE, 0, 0);
    require(lineCount >= 20 && firstBefore == 0, "Confirm-scroll message did not start at top of overflowing text");

    // Release the fixture's fake gamepad to tap D-Pad Down and scroll the message without moving button focus.
    SetEvent(dpiEv);
    require(WaitForSingleObject(scrollEv, 4000) == WAIT_OBJECT_0,
            "Confirm-scroll fake gamepad did not complete vertical scroll input");
    const LRESULT firstAfter = SendMessageW(edit, EM_GETFIRSTVISIBLELINE, 0, 0);
    require(firstAfter > firstBefore, "Controller vertical input did not scroll overflowing confirmation text");
    require(focused(confirm) == GetDlgItem(confirm, IDCANCEL),
            "Controller vertical scroll disturbed confirmation button focus");

    DWORD code{};
    require(WaitForSingleObject(viewer.pi.hProcess, 4000) == WAIT_OBJECT_0 &&
                GetExitCodeProcess(viewer.pi.hProcess, &code) && code == 0,
            "Confirm-scroll fixture did not cancel cleanly with B");
    std::cout << (rtl ? "RTL" : "LTR") << " confirm-dialog DPI overflow + controller scroll test passed\n";
}
} // namespace

int wmain(int argc, wchar_t** argv) {
    const bool softwareOnly=argc==4 && std::wstring_view(argv[3])==L"--software-only";
    if (argc != 3 && !softwareOnly) return 2;
    // Measure the viewer's windows in physical pixels, matching GetDpiForWindow.
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    std::wstring name = L"BooResultsUi_" + std::to_wstring(GetCurrentProcessId());
    HDESK original = GetThreadDesktop(GetCurrentThreadId());
    HDESK desktop = CreateDesktopW(name.c_str(), nullptr, nullptr, 0, GENERIC_ALL, nullptr);
    if (!desktop) { std::cerr << "CreateDesktop failed: " << GetLastError() << "\n"; return 3; }
    int result = 0;
    try {
        require(SetThreadDesktop(desktop) != FALSE, "Could not attach test thread to private desktop");
        require(SUCCEEDED(CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED)), "Could not initialize MSAA test apartment");
        struct Apartment { ~Apartment() { CoUninitialize(); } } apartment;
        const auto exe = std::filesystem::absolute(argv[1]);
        run(desktop, name, exe, true);
        if (!softwareOnly) run(desktop, name, exe, false);
        const auto fixture = std::filesystem::absolute(argv[2]);
        testFixtureCard(desktop,name,fixture,false);
        testFixtureCard(desktop,name,fixture,true);
        testFixtureCard(desktop,name,fixture,false,true);
        testSuspendAfterReset(desktop, name, fixture);
        testGamepadFixture(desktop, name, fixture, false);
        testGamepadFixture(desktop, name, fixture, true);
        testConfirmDialogOverflowScroll(desktop, name, fixture, false);
        testConfirmDialogOverflowScroll(desktop, name, fixture, true);
    } catch (const std::exception& e) {
        std::cerr << e.what() << "\n";
        result = 1;
    }
    SetThreadDesktop(original);
    CloseDesktop(desktop);
    return result;
}
