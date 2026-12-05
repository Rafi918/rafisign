/**
 * Minimal umbrella header for the vendored WebDriverAgentLib module.
 *
 * This is NOT the upstream WebDriverAgentLib.h (excluded in Package.swift):
 * the upstream umbrella imports ~80 headers including CDStructures.h, which
 * is not shipped in the v16.15.3 sources. The panel's agent mode needs
 * exactly two public interfaces — the server (FBWebServer) and its
 * configuration (FBConfiguration) — the same two the official
 * WebDriverAgentRunner test uses to boot the server.
 */

#import <Foundation/Foundation.h>

#import "FBWebServer.h"
#import "FBConfiguration.h"
