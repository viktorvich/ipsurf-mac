// Chromium's own texts name this product «IPSurf»: settings, menus, dialogs and error pages.
// Where they name the Chromium project itself (credits, licenses, ChromiumOS), they stay.
#pragma once

#include "include/cef_resource_bundle_handler.h"

/// For every process that shows texts: the browser and its helpers.
CefRefPtr<CefResourceBundleHandler> ProductNameHandler();
