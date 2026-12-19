#import "IPSEngine.h"

#import <os/log.h>

#include <deque>
#include <mutex>
#include <set>
#include <string>
#include <vector>

#include "Pages.h"
#include "ProductName.h"
#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_command_line.h"
#include "include/cef_cookie.h"
#include "include/cef_id_mappers.h"
#include "include/cef_preference.h"
#include "include/cef_request_context.h"
#include "include/cef_version.h"
#include "include/wrapper/cef_helpers.h"
#include "include/wrapper/cef_library_loader.h"

namespace {

// The route chip is drawn by IPSurf's engine patch (tools/cef/patches/chromium/route-chip);
// it reads these Local State preferences and sends this command back.
constexpr char kChipLabel[] = "ipsurf.route_chip.label";
constexpr char kChipHint[] = "ipsurf.route_chip.hint";
constexpr char kChipState[] = "ipsurf.route_chip.state";
constexpr int kChipCommand = 26501;
// Restores the last session (tools/cef/patches/cef/session-restore).
constexpr char kRestoreRequest[] = "ipsurf.session.restore_request";
// Which first-run settings a browser profile has had.
constexpr char kDefaultsVersion[] = "ipsurf.defaults_version";
constexpr int kDefaults = 1;

CefString ToCef(NSString *string) { return CefString(string.UTF8String ?: ""); }

NSString *ToNS(const CefString &string) {
    return [NSString stringWithUTF8String:string.ToString().c_str()] ?: @"";
}

CefRefPtr<CefValue> BoolValue(bool value) {
    auto v = CefValue::Create();
    v->SetBool(value);
    return v;
}

CefRefPtr<CefValue> IntValue(int value) {
    auto v = CefValue::Create();
    v->SetInt(value);
    return v;
}

CefRefPtr<CefValue> StringValue(const CefString &value) {
    auto v = CefValue::Create();
    v->SetString(value);
    return v;
}

int CommandID(const char *name) {
    int identifier = cef_id_for_command_id_name(name);
    return identifier > 0 ? identifier : 0;
}

}  // namespace

@interface IPSEngine ()
- (void)contextInitialized;
- (void)routeChipPressed;
- (void)lastWindowClosed;
- (void)relaunchRequested;
@end

// MARK: - the application object

@interface IPSApplication : NSApplication <CefAppProtocol> {
    BOOL _handlingSendEvent;
}
@property(nonatomic, weak) IPSEngine *engine;
@end

@implementation IPSApplication

- (BOOL)isHandlingSendEvent {
    return _handlingSendEvent;
}

- (void)setHandlingSendEvent:(BOOL)handlingSendEvent {
    _handlingSendEvent = handlingSendEvent;
}

- (void)sendEvent:(NSEvent *)event {
    CefScopedSendingEvent sending;
    [super sendEvent:event];
}

/// Every quit comes here: the menu, the Dock, logout - and Chromium's own Quit (⌘Q, chrome://quit),
/// which the engine patch «mac-quit» sends back to the application.
- (void)terminate:(id)sender {
    if (self.engine.isRunning) {
        [self.engine quit];
        return;
    }
    [super terminate:sender];
}

@end

// MARK: - the client of every browser

namespace {

class EngineClient final : public CefClient,
                           public CefLifeSpanHandler,
                           public CefRequestHandler,
                           public CefLoadHandler,
                           public CefFocusHandler,
                           public CefCommandHandler {
  public:
    EngineClient(IPSEngine *engine, int port, std::string user, std::string password)
        : engine_(engine), port_(port), user_(std::move(user)), password_(std::move(password)) {
        for (const char *name : {"IDC_ROUTE_MEDIA", "IDC_SHOW_TRANSLATE", "IDC_SHOW_AVATAR_MENU",
                                 "IDC_MANAGE_EXTENSIONS", "IDC_EXTENSIONS_SUBMENU", "IDC_CHROME_LABS",
                                 "IDC_CUSTOMIZE_CHROME", "IDC_HELP_MENU", "IDC_FEEDBACK",
                                 "IDC_SEND_TAB_TO_SELF", "IDC_INSTALL_PWA", "IDC_CREATE_SHORTCUT",
                                 "IDC_CONTENT_CONTEXT_LENS_REGION_SEARCH", "IDC_SHOW_SIGNIN",
                                 "IDC_SHOW_GOOGLE_LENS", "IDC_ABOUT", "IDC_UPGRADE_DIALOG",
                                 // Chromium's own profiles: here a profile is a server.
                                 "IDC_PROFILE_MENU_IN_APP_MENU"}) {
            if (int identifier = CommandID(name)) {
                hidden_.insert(identifier);
            }
        }
    }

    void SetCredential(std::string user, std::string password) {
        std::lock_guard<std::mutex> lock(mutex_);
        user_ = std::move(user);
        password_ = std::move(password);
    }

    CefRefPtr<CefBrowser> Current() {
        if (focused_) {
            return focused_;
        }
        return browsers_.empty() ? nullptr : browsers_.back();
    }

    bool Empty() const { return browsers_.empty(); }

    void CloseAll() {
        auto all = browsers_;
        for (auto &browser : all) {
            browser->GetHost()->CloseBrowser(false);
        }
    }

    void LoadInNextTab(const CefString &url) { next_.push_back(url); }
    /// A window is on its way (the previous session, or a new one); pages asked for meanwhile
    /// open once it is there.
    void ExpectWindow() { expecting_ = true; }
    bool Expecting() const { return expecting_ && browsers_.empty(); }
    void OpenWhenWindowAppears(const CefString &url) { waiting_.push_back(url); }

    void ReloadFailed() {
        auto all = browsers_;
        for (auto &browser : all) {
            if (failed_.count(browser->GetIdentifier())) {
                browser->Reload();
            }
        }
    }

    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
    CefRefPtr<CefFocusHandler> GetFocusHandler() override { return this; }
    CefRefPtr<CefCommandHandler> GetCommandHandler() override { return this; }

    // Chromium's windows and tabs; each tab is a browser here.
    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        CEF_REQUIRE_UI_THREAD();
        expecting_ = false;
        browsers_.push_back(browser);
        if (!next_.empty()) {
            CefString url = next_.front();
            next_.pop_front();
            dispatch_async(dispatch_get_main_queue(), ^{
              browser->GetMainFrame()->LoadURL(url);
            });
        } else if (!waiting_.empty()) {
            NSMutableArray<NSString *> *pages = [NSMutableArray array];
            for (const CefString &url : waiting_) {
                [pages addObject:ToNS(url)];
            }
            waiting_.clear();
            dispatch_async(dispatch_get_main_queue(), ^{
              for (NSString *page in pages) {
                  [engine_ openPage:page];
              }
            });
        }
    }

    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        CEF_REQUIRE_UI_THREAD();
        failed_.erase(browser->GetIdentifier());
        if (focused_ && focused_->IsSame(browser)) {
            focused_ = nullptr;
        }
        for (auto it = browsers_.begin(); it != browsers_.end(); ++it) {
            if ((*it)->IsSame(browser)) {
                browsers_.erase(it);
                break;
            }
        }
        if (browsers_.empty()) {
            [engine_ lastWindowClosed];
        }
    }

    void OnGotFocus(CefRefPtr<CefBrowser> browser) override { focused_ = browser; }

    // The only password the app answers is its own gate's; website passwords are Chromium's.
    bool GetAuthCredentials(CefRefPtr<CefBrowser>, const CefString &, bool isProxy, const CefString &, int port,
                            const CefString &, const CefString &,
                            CefRefPtr<CefAuthCallback> callback) override {
        if (!isProxy || port != port_) {
            return false;
        }
        std::lock_guard<std::mutex> lock(mutex_);
        callback->Continue(user_, password_);
        return true;
    }

    void OnLoadError(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, ErrorCode code, const CefString &,
                     const CefString &) override {
        if (!frame->IsMain()) {
            return;
        }
        switch (code) {
            case ERR_PROXY_CONNECTION_FAILED:
            case ERR_TUNNEL_CONNECTION_FAILED:
            case ERR_CONNECTION_CLOSED:
            case ERR_CONNECTION_RESET:
            case ERR_CONNECTION_ABORTED:
            case ERR_CONNECTION_FAILED:
            case ERR_CONNECTION_TIMED_OUT:
            case ERR_TIMED_OUT:
            case ERR_EMPTY_RESPONSE:
                failed_.insert(browser->GetIdentifier());
                break;
            default:
                break;
        }
    }

    void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int) override {
        if (frame->IsMain() && frame->GetURL().ToString().rfind("chrome-error:", 0) != 0) {
            failed_.erase(browser->GetIdentifier());
        }
    }

    bool OnChromeCommand(CefRefPtr<CefBrowser> browser, int command, cef_window_open_disposition_t) override {
        if (command != kChipCommand) {
            return false;
        }
        focused_ = browser;
        dispatch_async(dispatch_get_main_queue(), ^{
          [engine_ routeChipPressed];
        });
        return true;
    }

    bool IsChromeAppMenuItemVisible(CefRefPtr<CefBrowser>, int command) override { return !hidden_.count(command); }

    bool IsChromePageActionIconVisible(cef_chrome_page_action_icon_type_t icon) override {
        switch (icon) {
            case CEF_CPAIT_TRANSLATE:
            case CEF_CPAIT_LENS_OVERLAY:
            case CEF_CPAIT_LENS_OVERLAY_HOMEWORK:
            case CEF_CPAIT_SHARING_HUB:
            case CEF_CPAIT_PWA_INSTALL:
            case CEF_CPAIT_PRICE_TRACKING:
            case CEF_CPAIT_PRICE_INSIGHTS:
            case CEF_CPAIT_DISCOUNTS:
            case CEF_CPAIT_PAYMENTS_OFFER_NOTIFICATION:
            case CEF_CPAIT_AI_MODE:
            case CEF_CPAIT_GLIC:
            case CEF_CPAIT_INDIGO:
            case CEF_CPAIT_OPTIMIZATION_GUIDE:
            case CEF_CPAIT_PRODUCT_SPECIFICATIONS:
            case CEF_CPAIT_CLICK_TO_CALL:
                return false;
            default:
                return true;
        }
    }

    bool IsChromeToolbarButtonVisible(cef_chrome_toolbar_button_type_t button) override {
        return button != CEF_CTBT_AVATAR;
    }

  private:
    __weak IPSEngine *engine_;
    const int port_;
    std::mutex mutex_;
    std::string user_;
    std::string password_;
    std::vector<CefRefPtr<CefBrowser>> browsers_;
    CefRefPtr<CefBrowser> focused_;
    std::set<int> failed_;
    std::set<int> hidden_;
    std::deque<CefString> next_;
    std::vector<CefString> waiting_;
    bool expecting_ = false;

    IMPLEMENT_REFCOUNTING(EngineClient);
};

// MARK: - Chromium's application

class EngineApp final : public CefApp, public CefBrowserProcessHandler {
  public:
    EngineApp(IPSEngine *engine, int port, CefRefPtr<EngineClient> client) : engine_(engine), port_(port), client_(client) {}

    CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }
    CefRefPtr<CefResourceBundleHandler> GetResourceBundleHandler() override { return names_; }

    void OnRegisterCustomSchemes(CefRawPtr<CefSchemeRegistrar> registrar) override { RegisterPageScheme(registrar); }

    // Nobody can pass switches to the app (command_line_args_disabled): these are all of them.
    void OnBeforeCommandLineProcessing(const CefString &type, CefRefPtr<CefCommandLine> line) override {
        if (!type.empty()) {
            return;
        }
        const std::string proxy = "http://127.0.0.1:" + std::to_string(port_);
        line->AppendSwitchWithValue("proxy-server", proxy);
        // Without this Chromium would reach localhost addresses of pages directly.
        line->AppendSwitchWithValue("proxy-bypass-list", "<-loopback>");
        // No name is resolved on this Mac: the gate and the server resolve them.
        line->AppendSwitchWithValue("host-resolver-rules", "MAP * ~NOTFOUND, EXCLUDE 127.0.0.1");
        line->AppendSwitchWithValue("force-webrtc-ip-handling-policy", "disable_non_proxied_udp");
        std::string disabled = line->GetSwitchValue("disable-features").ToString();
        if (!disabled.empty()) {
            disabled += ",";
        }
        // Website notifications stay inside the browser (its own message centre): the system's
        // notification service would ask for permission as the browser starts. Chromium's AI
        // features send pages to Google; they are off. WebRTC would open the mDNS port on every
        // interface for the first page that uses it (and macOS would ask for the local network)
        // to hide local addresses that this policy never gathers.
        disabled +=
            "NetworkTimeServiceQuerying,OptimizationHints,OptimizationGuideModelDownloading,"
            "AutofillServerCommunication,MediaRouter,Translate,SystemNotifications,"
            "Glic,SkillsEnabled,GoogleSearchAiModeWorkspace,WebRtcHideLocalIpsWithMdns";
        line->AppendSwitchWithValue("disable-features", disabled);
        // No probe of this Mac for on-device AI models, so its service process never starts
        // (8 is «GPU blocked»).
        line->AppendSwitchWithValue("optimization-guide-performance-class", "8");
        for (const char *flag :
             {"disable-quic", "disable-background-networking", "disable-component-update", "disable-extensions",
              "disable-sync", "disable-domain-reliability", "disable-client-side-phishing-detection",
              "disable-default-apps", "disable-breakpad", "metrics-recording-only", "no-first-run",
              "no-default-browser-check", "disable-search-engine-choice-screen"}) {
            line->AppendSwitch(flag);
        }
    }

    void OnRegisterCustomPreferences(cef_preferences_type_t type, CefRawPtr<CefPreferenceRegistrar> registrar) override {
        if (type == CEF_PREFERENCES_TYPE_GLOBAL) {
            registrar->AddPreference(kChipLabel, StringValue(""));
            registrar->AddPreference(kChipHint, StringValue(""));
            registrar->AddPreference(kChipState, IntValue(0));
            registrar->AddPreference(kRestoreRequest, IntValue(0));
        } else {
            registrar->AddPreference(kDefaultsVersion, IntValue(0));
        }
    }

    void OnContextInitialized() override { [engine_ contextInitialized]; }

    CefRefPtr<CefClient> GetDefaultClient() override { return client_; }

    bool OnAlreadyRunningAppRelaunch(CefRefPtr<CefCommandLine>, const CefString &) override {
        dispatch_async(dispatch_get_main_queue(), ^{
          [engine_ relaunchRequested];
        });
        return true;
    }

  private:
    __weak IPSEngine *engine_;
    const int port_;
    CefRefPtr<EngineClient> client_;
    const CefRefPtr<CefResourceBundleHandler> names_ = ProductNameHandler();

    IMPLEMENT_REFCOUNTING(EngineApp);
};

}  // namespace

// MARK: - the engine

@implementation IPSEngineSettings
@end

@implementation IPSEngine {
    IPSEngineSettings *_settings;
    __weak id<IPSEngineDelegate> _delegate;
    CefRefPtr<EngineClient> _client;
    CefRefPtr<EngineApp> _app;
    BOOL _running;
    BOOL _ready;
    BOOL _awaitingChrome;
    BOOL _closing;
    NSString *_chipLabel;
    NSString *_chipHint;
    IPSRouteState _chipState;
}

+ (void)createApplication {
    [IPSApplication sharedApplication];
}

+ (BOOL)loadLibrary {
    static CefScopedLibraryLoader loader;
    static BOOL loaded = loader.LoadInMain();
    return loaded;
}

+ (NSInteger)commandNamed:(NSString *)name {
    return CommandID(name.UTF8String);
}

+ (NSString *)chromiumVersion {
    return @CEF_VERSION;
}

- (instancetype)initWithSettings:(IPSEngineSettings *)settings delegate:(id<IPSEngineDelegate>)delegate {
    if (self = [super init]) {
        _settings = settings;
        _delegate = delegate;
        _chipLabel = @"";
        _chipHint = @"";
        _chipState = IPSRouteStateChecking;
        ((IPSApplication *)NSApp).engine = self;
    }
    return self;
}

- (BOOL)startWithArgc:(int)argc argv:(char **)argv {
    CefMainArgs arguments(argc, argv);
    CefSettings settings;
    settings.no_sandbox = false;
    settings.command_line_args_disabled = true;
    settings.persist_session_cookies = true;
    settings.log_severity = LOGSEVERITY_DISABLE;
    CefString(&settings.log_file) = "/dev/null";
    CefString(&settings.root_cache_path) = ToCef(_settings.dataDirectory);
    CefString(&settings.cache_path) = ToCef(_settings.dataDirectory);
    CefString(&settings.locale) = ToCef(_settings.locale);
    CefString(&settings.accept_language_list) = ToCef(_settings.acceptLanguages);
    CefString(&settings.keychain_service_name) = ToCef(_settings.keychainService);
    CefString(&settings.keychain_account_name) = "IPSurf for Mac";
    _client = new EngineClient(self, int(_settings.proxyPort), _settings.proxyUser.UTF8String,
                               _settings.proxyPassword.UTF8String);
    _app = new EngineApp(self, int(_settings.proxyPort), _client);
    _running = CefInitialize(arguments, settings, _app, nullptr);
    return _running;
}

- (void)run {
    CefRunMessageLoop();
}

- (void)shutDown {
    _running = NO;
    _ready = NO;
    _client = nullptr;
    _app = nullptr;
    CefShutdown();
}

- (BOOL)isRunning {
    return _running;
}

- (BOOL)hasWindows {
    return _client && !_client->Empty();
}

- (nullable NSString *)set:(const char *)name
                        to:(CefRefPtr<CefValue>)value
                        in:(CefRefPtr<CefPreferenceManager>)manager {
    CefString error;
    if (manager && manager->SetPreference(name, value, error)) {
        return nil;
    }
    return [NSString stringWithFormat:@"%s: %@", name, ToNS(error)];
}

/// nil, or what could not be applied of the preferences privacy depends on.
- (nullable NSString *)applyPreferences {
    CefRefPtr<CefRequestContext> profile = CefRequestContext::GetGlobalContext();
    CefRefPtr<CefPreferenceManager> local = CefPreferenceManager::GetGlobalPreferenceManager();
    NSString *failure =
        [self set:"webrtc.ip_handling_policy" to:StringValue("disable_non_proxied_udp") in:profile]
            ?: [self set:"profile.default_content_setting_values.geolocation" to:IntValue(2) in:profile]
            ?: [self set:"dns_over_https.mode" to:StringValue("off") in:local];
    if (failure) {
        return failure;
    }
    // Services of Chromium that would send what is typed or visited somewhere on their own, and
    // Chromium's own profiles and sign-in: here a profile is a server.
    struct Setting {
        CefRefPtr<CefPreferenceManager> in;
        const char *name;
        CefRefPtr<CefValue> value;
    };
    for (const Setting &setting : {Setting{profile, "search.suggest_enabled", BoolValue(false)},
                                   Setting{profile, "net.network_prediction_options", IntValue(2)},
                                   Setting{profile, "safebrowsing.enabled", BoolValue(false)},
                                   Setting{profile, "translate.enabled", BoolValue(false)},
                                   Setting{profile, "alternate_error_pages.enabled", BoolValue(false)},
                                   Setting{profile, "profile.password_manager_leak_detection", BoolValue(false)},
                                   Setting{profile, "signin.allowed", BoolValue(false)},
                                   Setting{profile, "signin.allowed_on_next_startup", BoolValue(false)},
                                   Setting{local, "profile.add_person_enabled", BoolValue(false)},
                                   Setting{local, "profile.browser_guest_enabled", BoolValue(false)}}) {
        if (NSString *problem = [self set:setting.name to:setting.value in:setting.in]) {
            os_log_info(OS_LOG_DEFAULT, "preference not applied: %{public}@", problem);
        }
    }
    CefRefPtr<CefValue> version = profile->GetPreference(kDefaultsVersion);
    if (!version || version->GetInt() < kDefaults) {
        // A new browser profile: open tabs come back, favourites are in view.
        [self set:"session.restore_on_startup" to:IntValue(1) in:profile];
        [self set:"bookmark_bar.show_on_all_tabs" to:BoolValue(true) in:profile];
        [self set:kDefaultsVersion to:IntValue(kDefaults) in:profile];
    }
    return nil;
}

- (void)contextInitialized {
    _ready = YES;
    if (NSString *failure = [self applyPreferences]) {
        [_delegate engineDidFailWithMessage:failure];
        return;
    }
    ServePages(_settings.resourcesDirectory.UTF8String, _settings.startPage, _settings.leakTestFacts);
    [self applyRoute];
    CefRefPtr<CefValue> startup = CefRequestContext::GetGlobalContext()->GetPreference("session.restore_on_startup");
    if (startup && startup->GetInt() == 1) {
        _client->ExpectWindow();
        CefString error;
        CefPreferenceManager::GetGlobalPreferenceManager()->SetPreference(
            kRestoreRequest, IntValue(int(arc4random_uniform(INT32_MAX - 1)) + 1), error);
        // Restored windows arrive by themselves; if none does, open one.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
          if (self->_running && !self->_closing && !self.hasWindows) {
              [self createWindow:"chrome://newtab/"];
          }
        });
    } else {
        [self openWindow];
    }
    [_delegate engineDidStart];
}

- (void)showRoute:(NSString *)label hint:(NSString *)hint state:(IPSRouteState)state {
    _chipLabel = [label copy];
    _chipHint = [hint copy];
    _chipState = state;
    [self applyRoute];
}

/// The engine may call back (-contextInitialized) while CefInitialize is still running, so the
/// context's readiness decides here, not -isRunning.
- (void)applyRoute {
    if (!_ready) {
        return;
    }
    CefRefPtr<CefPreferenceManager> local = CefPreferenceManager::GetGlobalPreferenceManager();
    [self set:kChipState to:IntValue(int(_chipState)) in:local];
    [self set:kChipHint to:StringValue(ToCef(_chipHint)) in:local];
    [self set:kChipLabel to:StringValue(ToCef(_chipLabel)) in:local];
}

- (void)updateProxyUser:(NSString *)user password:(NSString *)password {
    if (_client) {
        _client->SetCredential(user.UTF8String, password.UTF8String);
    }
}

- (void)createWindow:(const CefString &)url {
    CefWindowInfo info;
    info.runtime_style = CEF_RUNTIME_STYLE_CHROME;
    CefBrowserSettings settings;
    _client->ExpectWindow();
    CefBrowserHost::CreateBrowser(info, _client, url, settings, nullptr, nullptr);
}

- (void)openWindow {
    if (!_ready || !_client) {
        return;
    }
    CefRefPtr<CefBrowser> current = _client->Current();
    if (current) {
        current->GetHost()->ExecuteChromeCommand(CommandID("IDC_NEW_WINDOW"), CEF_WOD_CURRENT_TAB);
    } else {
        [self createWindow:"chrome://newtab/"];
    }
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)openPage:(NSString *)url {
    if (!_ready || !_client) {
        return;
    }
    CefRefPtr<CefBrowser> current = _client->Current();
    if (current) {
        _client->LoadInNextTab(ToCef(url));
        current->GetHost()->ExecuteChromeCommand(CommandID("IDC_NEW_TAB"), CEF_WOD_CURRENT_TAB);
    } else if (_client->Expecting()) {
        _client->OpenWhenWindowAppears(ToCef(url));
    } else {
        [self createWindow:ToCef(url)];
    }
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)reloadFailedPages {
    if (_client) {
        _client->ReloadFailed();
    }
}

// MARK: quitting
//
// Chromium's own Quit first (IDC_EXIT). It comes back through -terminate: and then closes every
// window itself, marked as quitting, so windows and tabs are restored next time (patch «mac-quit»);
// pages may ask to stay. The loop ends with the last window.

- (void)quit {
    if (!_running) {
        return;
    }
    if (_closing) {
        // Asked again (a page had asked to stay, perhaps): close what is left.
        [self closeAll];
        return;
    }
    if (_awaitingChrome) {
        _awaitingChrome = NO;
        _closing = YES;
        [self allowStaying];
        return;
    }
    CefRefPtr<CefBrowser> current = _client ? _client->Current() : nullptr;
    if (!current) {
        _closing = YES;
        CefQuitMessageLoop();
        return;
    }
    _awaitingChrome = YES;
    current->GetHost()->ExecuteChromeCommand(CommandID("IDC_EXIT"), CEF_WOD_CURRENT_TAB);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      if (self->_awaitingChrome) {
          // Chromium did not come back (an unpatched engine): close the windows anyway.
          self->_awaitingChrome = NO;
          self->_closing = YES;
          [self closeAll];
      }
    });
}

- (void)closeAll {
    if (!_client || _client->Empty()) {
        CefQuitMessageLoop();
        return;
    }
    _client->CloseAll();
    [self allowStaying];
}

/// A page may ask to stay, and the person may agree: then the app goes on.
- (void)allowStaying {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      if (self->_running && self.hasWindows) {
          self->_closing = NO;
      }
    });
}

- (void)abortNow {
    if (CefRefPtr<CefCookieManager> cookies = CefCookieManager::GetGlobalManager(nullptr)) {
        cookies->FlushStore(nullptr);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
      _exit(3);
    });
}

- (void)routeChipPressed {
    [_delegate engineRouteChipPressed];
}

- (void)lastWindowClosed {
    if (_closing) {
        CefQuitMessageLoop();
    } else {
        [_delegate engineDidCloseLastWindow];
    }
}

- (void)relaunchRequested {
    if (!self.hasWindows) {
        [self openWindow];
    }
    [NSApp activateIgnoringOtherApps:YES];
}

@end
