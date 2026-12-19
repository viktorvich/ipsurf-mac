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

/// The leak test with the facts of this moment in place of its marker, as a JSON string literal; without them the
/// page keeps the marker's empty string and reads its address.
NSData *LeakTest(NSString *file, NSString *facts) {
    NSString *page = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil];
    if (!page) {
        return nil;
    }
    if (facts.length) {
        NSData *json = [NSJSONSerialization dataWithJSONObject:@[ facts ] options:0 error:nil];
        NSString *array = json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : nil;
        if (array.length > 2) {
            NSString *literal = [array substringWithRange:NSMakeRange(1, array.length - 2)];
            page = [page stringByReplacingOccurrencesOfString:@"/*IPSURF_FACTS*/\"\"" withString:literal];
        }
    }
    return [page dataUsingEncoding:NSUTF8StringEncoding];
}

class PageFactory final : public CefSchemeHandlerFactory {
  public:
    PageFactory(std::string resources, NSData * (^startPage)(void), NSString * (^leakTestFacts)(void))
        : resources_(std::move(resources)), start_([startPage copy]), facts_([leakTestFacts copy]) {}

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
            data = LeakTest([resources stringByAppendingPathComponent:@"leaktest.html"], facts_ ? facts_() : nil);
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
    NSString * (^const facts_)(void);
    IMPLEMENT_REFCOUNTING(PageFactory);
};

}  // namespace

void ServePages(const std::string &resources, NSData * (^startPage)(void), NSString * (^leakTestFacts)(void)) {
    CefRegisterSchemeHandlerFactory("ipsurf", "", new PageFactory(resources, startPage, leakTestFacts));
}
