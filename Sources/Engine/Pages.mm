#import <Foundation/Foundation.h>

#include "Pages.h"

#include "include/cef_parser.h"
#include "include/cef_stream.h"
#include "include/wrapper/cef_stream_resource_handler.h"

void RegisterPageScheme(CefRawPtr<CefSchemeRegistrar> registrar) {
    registrar->AddCustomScheme("ipsurf", CEF_SCHEME_OPTION_STANDARD | CEF_SCHEME_OPTION_SECURE |
                                             CEF_SCHEME_OPTION_CORS_ENABLED | CEF_SCHEME_OPTION_FETCH_ENABLED);
}

namespace {

class PageFactory final : public CefSchemeHandlerFactory {
  public:
    PageFactory(std::string resources, NSData * (^startPage)(void))
        : resources_(std::move(resources)), start_([startPage copy]) {}

    CefRefPtr<CefResourceHandler> Create(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, const CefString &,
                                         CefRefPtr<CefRequest> request) override {
        CefURLParts parts;
        if (!CefParseURL(request->GetURL(), parts)) {
            return nullptr;
        }
        // One page per name, and only as a tab's own page: no site embeds or fetches them, and
        // nothing else in the bundle is reachable.
        NSString *name = [NSString stringWithUTF8String:CefString(&parts.host).ToString().c_str()];
        NSString *path = [NSString stringWithUTF8String:CefString(&parts.path).ToString().c_str()];
        if (request->GetResourceType() != RT_MAIN_FRAME || ![path isEqualToString:@"/"]) {
            return nullptr;
        }
        NSData *data = nil;
        if ([name isEqualToString:@"start"]) {
            data = start_ ? start_() : nil;
        } else if ([name isEqualToString:@"leaktest"]) {
            NSString *resources = [NSString stringWithUTF8String:resources_.c_str()];
            data = [NSData dataWithContentsOfFile:[resources stringByAppendingPathComponent:@"leaktest.html"]];
        }
        if (!data.length) {
            return nullptr;
        }
        CefRefPtr<CefStreamReader> reader =
            CefStreamReader::CreateForData(const_cast<void *>(data.bytes), data.length);
        return new CefStreamResourceHandler("text/html", reader);
    }

  private:
    const std::string resources_;
    NSData * (^const start_)(void);
    IMPLEMENT_REFCOUNTING(PageFactory);
};

}  // namespace

void ServePages(const std::string &resources, NSData * (^startPage)(void)) {
    CefRegisterSchemeHandlerFactory("ipsurf", "", new PageFactory(resources, startPage));
}
