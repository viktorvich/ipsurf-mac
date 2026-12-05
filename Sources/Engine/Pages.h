// The app's own pages, ipsurf://<name>/: served from the app bundle, or made by the app.
#pragma once

#import <Foundation/Foundation.h>

#include <string>

#include "include/cef_app.h"
#include "include/cef_scheme.h"

/// Declares the ipsurf scheme. Every process, helpers included, must declare it the same way.
void RegisterPageScheme(CefRawPtr<CefSchemeRegistrar> registrar);

/// Serves the pages in the browser process: from `resources`, and the start page from `startPage`.
void ServePages(const std::string &resources, NSData * (^startPage)(void));
