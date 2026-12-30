#include "ui.h"

#include <notificationactivationcallback.h>
#include <roapi.h>
#include <shlobj.h>
#include <windows.data.xml.dom.h>
#include <windows.ui.notifications.h>
#include <winstring.h>


// Notifications of a program without a package. Windows is told the app's name, picture and activator in the registry,
// and calls the activator for a click, also one in the notification centre days later: it starts the app for that.

using namespace ABI::Windows::Data::Xml::Dom;
using namespace ABI::Windows::UI::Notifications;

namespace {

// Tokenboard's own, for as long as it exists: Windows keeps it with every notification it holds.
constexpr CLSID activator_identifier = {
    0x6d0a5c1e, 0x2b57, 0x4f0c, {0x9e, 0x31, 0x5a, 0x7c, 0x42, 0xd8, 0x90, 0xb6}
};
const wchar_t *const activator_text = L"{6D0A5C1E-2B57-4F0C-9E31-5A7C42D890B6}";
const wchar_t *const group = L"tokenboard";

tbw_toast_handler handle_click;
void *click_context;
Ref<IToastNotifier> notifier;
Ref<IToastNotificationManagerStatics> manager;

/// A string for a Windows Runtime call.
class Text {
public:
    explicit Text(const std::wstring &text) { WindowsCreateString(text.data(), UINT32(text.size()), &handle); }
    ~Text() { WindowsDeleteString(handle); }
    Text(const Text &) = delete;
    Text &operator=(const Text &) = delete;
    HSTRING get() const { return handle; }

private:
    HSTRING handle = nullptr;
};

/// Called on a thread of Windows' own.
class Activator final : public INotificationActivationCallback, public IClassFactory {
public:
    // One object for as long as the app runs.
    ULONG STDMETHODCALLTYPE AddRef() override { return 2; }
    ULONG STDMETHODCALLTYPE Release() override { return 1; }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID wanted, void **result) override {
        *result = nullptr;
        if (wanted == __uuidof(IUnknown) || wanted == __uuidof(IClassFactory)) {
            *result = static_cast<IClassFactory *>(this);
        } else if (wanted == __uuidof(INotificationActivationCallback)) {
            *result = static_cast<INotificationActivationCallback *>(this);
        }
        return *result ? S_OK : E_NOINTERFACE;
    }
    HRESULT STDMETHODCALLTYPE CreateInstance(IUnknown *outer, REFIID wanted, void **result) override {
        return outer ? CLASS_E_NOAGGREGATION : QueryInterface(wanted, result);
    }
    HRESULT STDMETHODCALLTYPE LockServer(BOOL) override { return S_OK; }

    HRESULT STDMETHODCALLTYPE Activate(LPCWSTR, LPCWSTR arguments, const NOTIFICATION_USER_INPUT_DATA *, ULONG) override {
        // Only this process may come forward now, not the one the user clicked in.
        AllowSetForegroundWindow(GetCurrentProcessId());
        char *argument = narrow(arguments ? arguments : L"");
        if (!argument) return E_OUTOFMEMORY;
        tbw_post([](void *context) {
            char *text = static_cast<char *>(context);
            if (handle_click) handle_click(click_context, text);
            free(text);
        }, argument);
        return S_OK;
    }
};

bool set_text(const std::wstring &key, const wchar_t *name, const std::wstring &value) {
    return RegSetKeyValueW(
        HKEY_CURRENT_USER, key.c_str(), name, REG_SZ, value.c_str(), DWORD((value.size() + 1) * sizeof(wchar_t))
    ) == ERROR_SUCCESS;
}

std::wstring program_path() {
    std::wstring path(32768, L'\0');
    path.resize(GetModuleFileNameW(nullptr, path.data(), DWORD(path.size())));
    return path;
}

std::wstring escaped(const std::wstring &text) {
    std::wstring result;
    for (wchar_t letter : text) {
        switch (letter) {
        case L'&': result += L"&amp;"; break;
        case L'<': result += L"&lt;"; break;
        case L'>': result += L"&gt;"; break;
        case L'"': result += L"&quot;"; break;
        // Not allowed in XML in any form.
        default: if (letter >= 32 || letter == L'\n' || letter == L'\t') result += letter;
        }
    }
    return result;
}

} // namespace

int tbw_toast_prepare(
    const char *identifier, const char *name, const char *icon, tbw_toast_handler handler, void *context
) {
    static Activator activator;
    if (notifier) return -1;
    std::wstring app = wide(identifier);
    std::wstring description = L"Software\\Classes\\AppUserModelId\\" + app;
    std::wstring server = std::wstring(L"Software\\Classes\\CLSID\\") + activator_text + L"\\LocalServer32";
    if (!set_text(description, L"DisplayName", wide(name)) || !set_text(description, L"IconUri", wide(icon))
        || !set_text(description, L"CustomActivator", activator_text)
        || !set_text(server, nullptr, L"\"" + program_path() + L"\" --background")) return -1;
    SetCurrentProcessExplicitAppUserModelID(app.c_str());

    DWORD registration = 0;
    if (FAILED(CoRegisterClassObject(
        activator_identifier, static_cast<IClassFactory *>(&activator), CLSCTX_LOCAL_SERVER, REGCLS_MULTIPLEUSE, &registration
    ))) return -1;
    Text factory(RuntimeClass_Windows_UI_Notifications_ToastNotificationManager);
    if (FAILED(RoGetActivationFactory(factory.get(), __uuidof(IToastNotificationManagerStatics), manager.out_void()))
        || FAILED(manager->CreateToastNotifierWithId(Text(app).get(), notifier.out()))) {
        CoRevokeClassObject(registration);
        return -1;
    }
    // Last, so nothing is called that the app gave up on. A click that came before this waits for the loop.
    handle_click = handler;
    click_context = context;
    return 0;
}

enum tbw_toast_permission tbw_toast_read_permission(void) {
    if (!notifier) return tbw_toast_unavailable;
    NotificationSetting setting = NotificationSetting_Enabled;
    // Windows does not know an app that never sent one; those are allowed.
    if (FAILED(notifier->get_Setting(&setting))) return tbw_toast_allowed;
    return setting == NotificationSetting_Enabled ? tbw_toast_allowed : tbw_toast_refused;
}

int tbw_toast_show(const char *tag, const char *title, const char *body, const char *button, const char *argument) {
    if (!notifier) return -1;
    std::wstring content = L"<toast launch=\"\"><visual><binding template=\"ToastGeneric\"><text>" + escaped(wide(title))
        + L"</text><text>" + escaped(wide(body)) + L"</text></binding></visual>";
    if (button) {
        content += L"<actions><action content=\"" + escaped(wide(button)) + L"\" arguments=\"" + escaped(wide(argument))
            + L"\"/></actions>";
    }
    content += L"</toast>";

    Ref<IInspectable> instance;
    Ref<IXmlDocument> document;
    Ref<IXmlDocumentIO> reader;
    Ref<IToastNotificationFactory> factory;
    Ref<IToastNotification> toast;
    Ref<IToastNotification2> tagged;
    // The longest tag every Windows takes is 64 characters.
    Text wide_tag(wide(tag).substr(0, 64)), wide_group(group);
    bool worked = SUCCEEDED(RoActivateInstance(Text(RuntimeClass_Windows_Data_Xml_Dom_XmlDocument).get(), instance.out()))
        && SUCCEEDED(instance->QueryInterface(__uuidof(IXmlDocument), document.out_void()))
        && SUCCEEDED(instance->QueryInterface(__uuidof(IXmlDocumentIO), reader.out_void()))
        && SUCCEEDED(reader->LoadXml(Text(content).get()))
        && SUCCEEDED(RoGetActivationFactory(
            Text(RuntimeClass_Windows_UI_Notifications_ToastNotification).get(), __uuidof(IToastNotificationFactory),
            factory.out_void()
        ))
        && SUCCEEDED(factory->CreateToastNotification(document.get(), toast.out()))
        && SUCCEEDED(toast->QueryInterface(__uuidof(IToastNotification2), tagged.out_void()))
        && SUCCEEDED(tagged->put_Tag(wide_tag.get())) && SUCCEEDED(tagged->put_Group(wide_group.get()))
        && SUCCEEDED(notifier->Show(toast.get()));
    return worked ? 0 : -1;
}
