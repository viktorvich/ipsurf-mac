// Chromium's helper processes (renderers, GPU, network and utilities), each its own signed app.
#include "Pages.h"
#include "ProductName.h"
#include "include/cef_app.h"
#include "include/cef_sandbox_mac.h"
#include "include/wrapper/cef_library_loader.h"

#include <arpa/inet.h>
#include <errno.h>
#include <os/log.h>
#include <sys/socket.h>
#include <unistd.h>

#include <string_view>

namespace {

class HelperApp final : public CefApp {
  public:
    void OnRegisterCustomSchemes(CefRawPtr<CefSchemeRegistrar> registrar) override { RegisterPageScheme(registrar); }
    CefRefPtr<CefResourceBundleHandler> GetResourceBundleHandler() override { return names_; }

  private:
    const CefRefPtr<CefResourceBundleHandler> names_ = ProductNameHandler();
    IMPLEMENT_REFCOUNTING(HelperApp);
};

bool IsNetworkProcess(int argc, char *argv[]) {
    for (int i = 1; i < argc; ++i) {
        if (std::string_view(argv[i]) == "--service-sandbox-type=network") {
            return true;
        }
    }
    return false;
}

// The engine's network process runs behind a kernel wall (tools/cef/patches/chromium/network-wall.patch):
// only loopback, where the route gate listens. The wall is proven before a single request: the sandbox
// must refuse a datagram to a documentation address. Without the wall the process does not serve pages.
// (Such a datagram cannot leave the Mac either way: the network filter holds the browser's datagrams.)
bool KernelWallHolds() {
    const int descriptor = socket(AF_INET, SOCK_DGRAM, 0);
    if (descriptor < 0) {
        return false;
    }
    sockaddr_in address = {};
    address.sin_len = sizeof(address);
    address.sin_family = AF_INET;
    address.sin_port = htons(9);
    inet_pton(AF_INET, "192.0.2.1", &address.sin_addr);
    const char byte = 0;
    const ssize_t sent =
        sendto(descriptor, &byte, 1, 0, reinterpret_cast<const sockaddr *>(&address), sizeof(address));
    const int error = errno;
    close(descriptor);
    return sent < 0 && error == EPERM;
}

}  // namespace

int main(int argc, char *argv[]) {
    CefScopedSandboxContext sandbox;
    if (!sandbox.Initialize(argc, argv)) {
        return 1;
    }
    if (IsNetworkProcess(argc, argv)) {
        if (!KernelWallHolds()) {
            os_log_fault(OS_LOG_DEFAULT, "IPSurf: the network process is not behind the sandbox wall; it stops");
            return 1;
        }
        os_log(OS_LOG_DEFAULT, "IPSurf: the network process is behind the sandbox wall");
    }
    CefScopedLibraryLoader library;
    if (!library.LoadInHelper()) {
        return 1;
    }
    return CefExecuteProcess(CefMainArgs(argc, argv), new HelperApp, nullptr);
}
