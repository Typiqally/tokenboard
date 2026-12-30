#include "window.h"

#include <algorithm>
#include <cmath>

#include <oleauto.h>
#include <uiautomation.h>

// A window tells screen readers what it holds through UI Automation: one provider per element, made when one asks.
// Every provider holds only the window's shared description and a number, so it stays valid while elements come and go.

const Element *Accessible::find(int32_t identifier) const {
    auto found = std::find_if(elements.begin(), elements.end(), [&](const Element &e) { return e.identifier == identifier; });
    return found == elements.end() ? nullptr : &*found;
}

namespace {

BSTR string_of(const std::wstring &text) { return SysAllocStringLen(text.data(), UINT(text.size())); }

VARIANT variant(bool value) {
    VARIANT result = {};
    result.vt = VT_BOOL;
    result.boolVal = value ? VARIANT_TRUE : VARIANT_FALSE;
    return result;
}
VARIANT variant(long value) {
    VARIANT result = {};
    result.vt = VT_I4;
    result.lVal = value;
    return result;
}
VARIANT variant(const std::wstring &value) {
    VARIANT result = {};
    if (value.empty()) return result;
    result.vt = VT_BSTR;
    result.bstrVal = string_of(value);
    return result;
}

class Provider final : public IRawElementProviderSimple, public IRawElementProviderFragment,
                       public IRawElementProviderFragmentRoot, public IInvokeProvider, public IToggleProvider {
public:
    /// 0 is the window itself.
    Provider(std::shared_ptr<Accessible> owner, int32_t identifier) : owner(std::move(owner)), identifier(identifier) {}

    // IUnknown

    ULONG STDMETHODCALLTYPE AddRef() override { return ULONG(InterlockedIncrement(&references)); }
    ULONG STDMETHODCALLTYPE Release() override {
        LONG left = InterlockedDecrement(&references);
        if (left == 0) delete this;
        return ULONG(left);
    }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID wanted, void **result) override {
        *result = nullptr;
        if (wanted == __uuidof(IUnknown) || wanted == __uuidof(IRawElementProviderSimple)) {
            *result = static_cast<IRawElementProviderSimple *>(this);
        } else if (wanted == __uuidof(IRawElementProviderFragment)) {
            *result = static_cast<IRawElementProviderFragment *>(this);
        } else if (wanted == __uuidof(IRawElementProviderFragmentRoot) && identifier == 0) {
            *result = static_cast<IRawElementProviderFragmentRoot *>(this);
        } else if (wanted == __uuidof(IInvokeProvider)) {
            *result = static_cast<IInvokeProvider *>(this);
        } else if (wanted == __uuidof(IToggleProvider)) {
            *result = static_cast<IToggleProvider *>(this);
        }
        if (!*result) return E_NOINTERFACE;
        AddRef();
        return S_OK;
    }

    // IRawElementProviderSimple

    HRESULT STDMETHODCALLTYPE get_ProviderOptions(ProviderOptions *result) override {
        // Calls arrive on the window's own thread.
        *result = static_cast<ProviderOptions>(ProviderOptions_ServerSideProvider | ProviderOptions_UseComThreading);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPatternProvider(PATTERNID pattern, IUnknown **result) override {
        *result = nullptr;
        const Element *element = owner->find(identifier);
        if (!element) return identifier == 0 && owner->window ? S_OK : UIA_E_ELEMENTNOTAVAILABLE;
        if (pattern == UIA_InvokePatternId && element->role == tbw_role_button) {
            *result = static_cast<IInvokeProvider *>(this);
        } else if (pattern == UIA_TogglePatternId && element->role == tbw_role_toggle) {
            *result = static_cast<IToggleProvider *>(this);
        }
        if (*result) AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPropertyValue(PROPERTYID property, VARIANT *result) override {
        *result = {};
        if (identifier == 0) {
            if (!owner->window) return UIA_E_ELEMENTNOTAVAILABLE;
            if (property == UIA_NamePropertyId) *result = variant(owner->title);
            if (property == UIA_ControlTypePropertyId) *result = variant(long(UIA_WindowControlTypeId));
            return S_OK;
        }
        const Element *element = owner->find(identifier);
        if (!element) return UIA_E_ELEMENTNOTAVAILABLE;
        switch (property) {
        case UIA_NamePropertyId: *result = variant(element->name); break;
        case UIA_HelpTextPropertyId: *result = variant(element->help); break;
        case UIA_AutomationIdPropertyId: *result = variant(std::to_wstring(identifier)); break;
        case UIA_ControlTypePropertyId: *result = variant(control_type(*element)); break;
        case UIA_IsKeyboardFocusablePropertyId: *result = variant((element->states & tbw_state_focusable) != 0); break;
        case UIA_HasKeyboardFocusPropertyId: *result = variant(owner->focus == identifier && has_keyboard()); break;
        case UIA_IsEnabledPropertyId: *result = variant((element->states & tbw_state_disabled) == 0); break;
        case UIA_IsContentElementPropertyId:
        case UIA_IsControlElementPropertyId: *result = variant(true); break;
        case UIA_HeadingLevelPropertyId:
            *result = variant(long(element->role == tbw_role_heading ? HeadingLevel1 : HeadingLevel_None));
            break;
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_HostRawElementProvider(IRawElementProviderSimple **result) override {
        *result = nullptr;
        if (identifier != 0) return S_OK;
        return owner->window ? UiaHostProviderFromHwnd(owner->window, result) : UIA_E_ELEMENTNOTAVAILABLE;
    }

    // IRawElementProviderFragment

    HRESULT STDMETHODCALLTYPE Navigate(NavigateDirection direction, IRawElementProviderFragment **result) override {
        *result = nullptr;
        if (!owner->window) return UIA_E_ELEMENTNOTAVAILABLE;
        const Element *element = owner->find(identifier);
        if (identifier != 0 && !element) return UIA_E_ELEMENTNOTAVAILABLE;
        const auto &all = owner->elements;
        switch (direction) {
        case NavigateDirection_Parent:
            // Windows itself knows what holds the window.
            if (element) give(element->parent, result);
            break;
        case NavigateDirection_FirstChild:
            for (const Element &other : all) if (other.parent == identifier) { give(other.identifier, result); break; }
            break;
        case NavigateDirection_LastChild:
            for (auto other = all.rbegin(); other != all.rend(); ++other) {
                if (other->parent == identifier) { give(other->identifier, result); break; }
            }
            break;
        case NavigateDirection_NextSibling:
            if (!element) break;
            for (const Element *other = element + 1; other < all.data() + all.size(); other++) {
                if (other->parent == element->parent) { give(other->identifier, result); break; }
            }
            break;
        case NavigateDirection_PreviousSibling:
            if (!element) break;
            for (const Element *other = element; other-- > all.data();) {
                if (other->parent == element->parent) { give(other->identifier, result); break; }
            }
            break;
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetRuntimeId(SAFEARRAY **result) override {
        *result = nullptr;
        if (identifier == 0) return S_OK;
        *result = SafeArrayCreateVector(VT_I4, 0, 2);
        if (!*result) return E_OUTOFMEMORY;
        int parts[] = {UiaAppendRuntimeId, identifier};
        for (LONG index = 0; index < 2; index++) SafeArrayPutElement(*result, &index, &parts[index]);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_BoundingRectangle(UiaRect *result) override {
        *result = {};
        const Element *element = owner->find(identifier);
        if (!owner->window) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!element) return S_OK;
        double scale = scale_of(owner->window);
        POINT origin = {};
        ClientToScreen(owner->window, &origin);
        *result = {
            origin.x + element->frame.x * scale, origin.y + element->frame.y * scale,
            element->frame.width * scale, element->frame.height * scale
        };
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetEmbeddedFragmentRoots(SAFEARRAY **result) override { *result = nullptr; return S_OK; }
    HRESULT STDMETHODCALLTYPE SetFocus() override {
        if (!owner->window) return UIA_E_ELEMENTNOTAVAILABLE;
        if (identifier != 0) act(tbw_action_focus);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_FragmentRoot(IRawElementProviderFragmentRoot **result) override {
        *result = owner->window ? new Provider(owner, 0) : nullptr;
        return owner->window ? S_OK : UIA_E_ELEMENTNOTAVAILABLE;
    }

    // IRawElementProviderFragmentRoot

    HRESULT STDMETHODCALLTYPE ElementProviderFromPoint(double x, double y, IRawElementProviderFragment **result) override {
        *result = nullptr;
        if (!owner->window) return UIA_E_ELEMENTNOTAVAILABLE;
        POINT origin = {};
        ClientToScreen(owner->window, &origin);
        double scale = scale_of(owner->window), px = (x - origin.x) / scale, py = (y - origin.y) / scale;
        int32_t hit = 0;
        // The last one is the innermost.
        for (const Element &element : owner->elements) {
            const tbw_rect &frame = element.frame;
            if (px >= frame.x && py >= frame.y && px < frame.x + frame.width && py < frame.y + frame.height) {
                hit = element.identifier;
            }
        }
        give(hit, result);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetFocus(IRawElementProviderFragment **result) override {
        *result = nullptr;
        if (owner->window && owner->find(owner->focus)) give(owner->focus, result);
        return S_OK;
    }

    // IInvokeProvider and IToggleProvider

    HRESULT STDMETHODCALLTYPE Invoke() override { return press(); }
    HRESULT STDMETHODCALLTYPE Toggle() override { return press(); }
    HRESULT STDMETHODCALLTYPE get_ToggleState(ToggleState *result) override {
        const Element *element = owner->find(identifier);
        if (!element) return UIA_E_ELEMENTNOTAVAILABLE;
        *result = element->states & tbw_state_on ? ToggleState_On : ToggleState_Off;
        return S_OK;
    }

private:
    ~Provider() = default;

    void give(int32_t other, IRawElementProviderFragment **result) const { *result = new Provider(owner, other); }
    bool has_keyboard() const { return ::GetFocus() == owner->window; }

    static long control_type(const Element &element) {
        switch (element.role) {
        case tbw_role_text:
        case tbw_role_heading: return UIA_TextControlTypeId;
        case tbw_role_button: return UIA_ButtonControlTypeId;
        case tbw_role_toggle: return UIA_ButtonControlTypeId;
        case tbw_role_picture: return UIA_ImageControlTypeId;
        case tbw_role_group: break;
        }
        return UIA_GroupControlTypeId;
    }

    HRESULT press() {
        const Element *element = owner->find(identifier);
        if (!element || !owner->window) return UIA_E_ELEMENTNOTAVAILABLE;
        if (element->states & tbw_state_disabled) return UIA_E_ELEMENTNOTENABLED;
        act(tbw_action_press);
        return S_OK;
    }

    /// Afterwards and from the loop: what a press opens would hold up whoever pressed.
    void act(tbw_action action) const {
        struct Request { std::shared_ptr<Accessible> owner; int32_t identifier; tbw_action action; };
        tbw_post([](void *context) {
            std::unique_ptr<Request> request(static_cast<Request *>(context));
            if (!request->owner->window) return;
            const tbw_window_handler &handler = request->owner->handler;
            handler.act(handler.context, request->identifier, request->action);
        }, new Request{owner, identifier, action});
    }

    LONG references = 1;
    std::shared_ptr<Accessible> owner;
    int32_t identifier;
};

Ref<IRawElementProviderSimple> provider(const tbw_window *window, int32_t identifier) {
    Ref<IRawElementProviderSimple> result;
    *result.out() = new Provider(window->accessible, identifier);
    return result;
}

} // namespace

LRESULT answer_screen_reader(tbw_window *window, WPARAM wparam, LPARAM lparam) {
    if (static_cast<LONG>(lparam) != static_cast<LONG>(UiaRootObjectId)) return 0;
    return UiaReturnRawElementProvider(window->handle, wparam, lparam, provider(window, 0).get());
}

void disconnect_screen_readers(tbw_window *window) {
    UiaReturnRawElementProvider(window->handle, 0, 0, nullptr);
}

void tbw_window_set_elements(tbw_window *window, const struct tbw_element *elements, size_t count) {
    Accessible &shared = *window->accessible;
    std::vector<Element> next;
    next.reserve(count);
    for (const tbw_element *e = elements; e != elements + count; e++) {
        next.push_back({e->identifier, e->parent, e->role, e->states, wide(e->name), wide(e->help), e->frame});
    }
    if (!UiaClientsAreListening()) { shared.elements = std::move(next); return; }

    std::vector<Element> previous = std::exchange(shared.elements, std::move(next));
    bool is_same_structure = previous.size() == shared.elements.size();
    for (size_t index = 0; is_same_structure && index < previous.size(); index++) {
        is_same_structure = previous[index].identifier == shared.elements[index].identifier;
    }
    if (!is_same_structure) {
        UiaRaiseStructureChangedEvent(provider(window, 0).get(), StructureChangeType_ChildrenInvalidated, nullptr, 0);
        return;
    }
    for (size_t index = 0; index < previous.size(); index++) {
        const Element &old = previous[index], &now = shared.elements[index];
        if (old.name != now.name) {
            VARIANT before = variant(old.name), after = variant(now.name);
            UiaRaiseAutomationPropertyChangedEvent(
                provider(window, now.identifier).get(), UIA_NamePropertyId, before, after
            );
            VariantClear(&before);
            VariantClear(&after);
        }
        if ((old.states ^ now.states) & tbw_state_on) {
            auto state = [](const Element &e) { return variant(long(e.states & tbw_state_on ? ToggleState_On : ToggleState_Off)); };
            UiaRaiseAutomationPropertyChangedEvent(
                provider(window, now.identifier).get(), UIA_ToggleToggleStatePropertyId, state(old), state(now)
            );
        }
    }
}

void tbw_window_set_focus(tbw_window *window, int32_t element) {
    if (std::exchange(window->accessible->focus, element) == element || element == 0) return;
    if (UiaClientsAreListening()) {
        UiaRaiseAutomationEvent(provider(window, element).get(), UIA_AutomationFocusChangedEventId);
    }
}
