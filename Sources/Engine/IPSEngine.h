// The browser engine (Chromium, through CEF) as the Swift app sees it. Everything here is used on
// the main thread.
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, IPSRouteState) {
    IPSRouteStateVerified = 1,
    IPSRouteStateChecking = 2,
    IPSRouteStateClosed = 3,
};

@interface IPSEngineSettings : NSObject
/// This server profile's browser data: cookies, history, bookmarks and open tabs.
@property(nonatomic, copy) NSString *dataDirectory;
@property(nonatomic) NSInteger proxyPort;
@property(nonatomic, copy) NSString *proxyUser;
@property(nonatomic, copy) NSString *proxyPassword;
/// The language of the interface and of pages ("ru" or "en-US") and the Accept-Language list.
@property(nonatomic, copy) NSString *locale;
@property(nonatomic, copy) NSString *acceptLanguages;
/// The login keychain item that encrypts cookies and saved passwords.
@property(nonatomic, copy) NSString *keychainService;
/// Where the app's own pages (ipsurf://) are read from.
@property(nonatomic, copy) NSString *resourcesDirectory;
/// The new-tab page (ipsurf://start/), made each time it opens. Called off the main thread.
@property(nonatomic, copy, nullable) NSData *_Nullable (^startPage)(void);
/// The leak test's facts as they are now (the query its page compares with), read each time the page loads: a
/// restored or reloaded test compares with the profile's present server, never with the one it was opened under.
/// Called off the main thread.
@property(nonatomic, copy, nullable) NSString *_Nullable (^leakTestFacts)(void);
@end

@protocol IPSEngineDelegate <NSObject>
/// Chromium is up with its network preferences in place; the first window is on its way.
- (void)engineDidStart;
/// A preference the privacy of the browser depends on could not be applied. Nothing was opened.
- (void)engineDidFailWithMessage:(NSString *)message NS_SWIFT_NAME(engineDidFail(message:));
/// The route chip of a window's toolbar was pressed.
- (void)engineRouteChipPressed;
/// The last window was closed; the app stays, as other Mac apps do.
- (void)engineDidCloseLastWindow;
@end

@interface IPSEngine : NSObject
/// Creates the application object Chromium needs. Call before anything touches NSApp.
+ (void)createApplication NS_SWIFT_NAME(createApplication());
/// Loads the Chromium framework from the app bundle.
+ (BOOL)loadLibrary NS_SWIFT_NAME(loadLibrary());
/// Chromium's number of a command such as "IDC_NEW_TAB", or 0.
+ (NSInteger)commandNamed:(NSString *)name NS_SWIFT_NAME(command(named:));
/// "158.0.7+g8900448+chromium-158.0.8127.108"
+ (NSString *)chromiumVersion NS_SWIFT_NAME(chromiumVersion());

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithSettings:(IPSEngineSettings *)settings
                        delegate:(id<IPSEngineDelegate>)delegate NS_DESIGNATED_INITIALIZER NS_SWIFT_NAME(init(settings:delegate:));
- (BOOL)startWithArgc:(int)argc argv:(char *_Nullable *_Nonnull)argv NS_SWIFT_NAME(start(argc:argv:));
/// Runs the application until a quit has closed every window.
- (void)run;
- (void)shutDown;

@property(nonatomic, readonly, getter=isRunning) BOOL running;
@property(nonatomic, readonly) BOOL hasWindows;

/// What the toolbar of every window shows about the route.
- (void)showRoute:(NSString *)label hint:(NSString *)hint state:(IPSRouteState)state NS_SWIFT_NAME(showRoute(_:hint:state:));
/// The gate's password after the route service restarted.
- (void)updateProxyUser:(NSString *)user password:(NSString *)password NS_SWIFT_NAME(updateProxy(user:password:));
- (void)openWindow;
/// Opens the address in a new tab of the current window, or in a new window.
- (void)openPage:(NSString *)url NS_SWIFT_NAME(openPage(_:));
/// Loads again the pages that failed while the route was closed.
- (void)reloadFailedPages;
/// Chromium's own quit: asks about unsaved pages, keeps the windows for the next start.
- (void)quit;
/// Ends the process at once, after saving cookies: for when pages must not live any longer.
- (void)abortNow;
@end

NS_ASSUME_NONNULL_END
