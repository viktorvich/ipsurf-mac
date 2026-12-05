#include "ProductName.h"

#include <string>
#include <string_view>

#include "include/cef_resource_bundle.h"

namespace {

constexpr std::u16string_view kProduct = u"IPSurf";

template <size_t count>
bool StartsWithAny(std::u16string_view text, const std::u16string_view (&words)[count]) {
    for (std::u16string_view word : words) {
        if (text.starts_with(word)) {
            return true;
        }
    }
    return false;
}

template <size_t count>
bool EndsWithAny(std::u16string_view text, const std::u16string_view (&words)[count]) {
    for (std::u16string_view word : words) {
        if (text.ends_with(word)) {
            return true;
        }
    }
    return false;
}

bool IsLatinLetter(char16_t c) { return (c >= u'a' && c <= u'z') || (c >= u'A' && c <= u'Z'); }

/// «Chromium» that is the project's own name: its authors, its operating system, the framework, the
/// open source project, or the name inside the link to it in the credits.
bool KeepsChromium(std::u16string_view before, std::u16string_view after) {
    constexpr std::u16string_view project[] = {u" Authors", u"OS", u" OS", u" Embedded", u" open source"};
    return StartsWithAny(after, project) || (before.ends_with(u">") && after.starts_with(u"</a>"));
}

/// «Chrome» that names something else than the browser it appears in: part of another word
/// (ChromeOS, Chromecast), Google's own browser and store, or the root store of certificates.
bool KeepsChrome(std::u16string_view before, std::u16string_view after) {
    if ((!after.empty() && IsLatinLetter(after.front())) || (!before.empty() && IsLatinLetter(before.back()))) {
        return true;
    }
    constexpr std::u16string_view things[] = {u" Web Store", u" OS", u" Enterprise", u" Root Store"};
    constexpr std::u16string_view owners[] = {u"Google ", u"ОС ", u"магазин ", u"магазина ", u"магазине ",
                                              u"магазином "};
    return StartsWithAny(after, things) || EndsWithAny(before, owners);
}

/// Replaces the engine's name in `text` where it means this browser. True if anything changed.
bool Rename(std::u16string &text, std::u16string_view engine,
            bool (*keeps)(std::u16string_view, std::u16string_view)) {
    bool changed = false;
    for (size_t at = text.find(engine); at != std::u16string::npos; at = text.find(engine, at + 1)) {
        const std::u16string_view view(text);
        if (!keeps(view.substr(0, at), view.substr(at + engine.size()))) {
            text.replace(at, engine.size(), kProduct);
            changed = true;
        }
    }
    return changed;
}

class ProductNames final : public CefResourceBundleHandler {
  public:
    bool GetLocalizedString(int string_id, CefString &string) override {
        // Reading the original asks this handler again: then it answers nothing.
        thread_local bool reading = false;
        if (reading) {
            return false;
        }
        CefRefPtr<CefResourceBundle> bundle = CefResourceBundle::GetGlobal();
        if (!bundle) {
            return false;
        }
        reading = true;
        std::u16string text = bundle->GetLocalizedString(string_id).ToString16();
        reading = false;
        const bool chromium = Rename(text, u"Chromium", KeepsChromium);
        const bool chrome = Rename(text, u"Chrome", KeepsChrome);
        if (chromium || chrome) {
            string = CefString(text);
        }
        return chromium || chrome;
    }

    bool GetDataResource(int, void *&, size_t &) override { return false; }
    bool GetDataResourceForScale(int, cef_scale_factor_t, void *&, size_t &) override { return false; }

  private:
    IMPLEMENT_REFCOUNTING(ProductNames);
};

}  // namespace

CefRefPtr<CefResourceBundleHandler> ProductNameHandler() { return new ProductNames; }
