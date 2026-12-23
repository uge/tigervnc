/* Copyright 2026 TigerVNC team
 * 
 * This is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation; either version 2 of the License, or
 * (at your option) any later version.
 * 
 * This software is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 * 
 * You should have received a copy of the GNU General Public License
 * along with this software; if not, write to the Free Software
 * Foundation, Inc., 59 Temple Place - Suite 330, Boston, MA  02111-1307,
 * USA.
 */

#ifdef HAVE_CONFIG_H
#include <config.h>
#endif

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>

#include <algorithm>
#include <list>
#include <stdexcept>

#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <core/Exception.h>
#include <core/LogWriter.h>
#include <core/string.h>
#include <core/xdgdirs.h>

#include <network/TcpSocket.h>

#include "../i18n.h"
#include "../parameters.h"
#include "../vncviewer.h"

#include "ConnectWindow.h"
#include "Prompts.h"
#include "SettingsWindow.h"
#include "util.h"

static core::LogWriter vlog("ConnectWindow");

static const char* SERVER_HISTORY = "tigervnc.history";

//////////////////////////////// History ///////////////////////////////

static bool sameServer(const std::string& a, const std::string& b)
{
  std::string hostA, hostB;
  int portA, portB;

  // UNIX socket?
  if ((a.find("/") != std::string::npos) ||
      (b.find("/") != std::string::npos))
    return a == b;

  try {
    network::getHostAndPort(a.c_str(), &hostA, &portA);
    network::getHostAndPort(b.c_str(), &hostB, &portB);
  } catch (std::exception& e) {
    return false;
  }

  return (hostA == hostB) && (portA == portB);
}

static std::string historyPath()
{
  const char* stateDir = core::getvncstatedir();
  if (stateDir == nullptr)
    throw std::runtime_error(_("Could not determine VNC state directory path"));
  return core::format("%s/%s", stateDir, SERVER_HISTORY);
}

static std::list<std::string> loadHistory()
{
  std::list<std::string> history;
  std::string path = historyPath();
  char line[256];
  int lineNr;
  FILE* f;

  f = fopen(path.c_str(), "r");
  if (!f) {
    if (errno == ENOENT)
      return history;
    throw core::posix_error(
      core::format(_("Could not open \"%s\""), path.c_str()), errno);
  }

  lineNr = 0;
  while (fgets(line, sizeof(line), f)) {
    std::string entry;

    lineNr++;
    if (strlen(line) == (sizeof(line) - 1)) {
      fclose(f);
      std::string msg = core::format(_("Failed to read line %d in "
                                       "file \"%s\""),
                                     lineNr, path.c_str());
      throw std::runtime_error(
        core::format("%s: %s", msg.c_str(), _("Line too long")));
    }

    line[strcspn(line, "\r\n")] = '\0';
    entry = line;
    if (entry.empty())
      continue;

    // Filter out duplicates, even if they have different formats
    if (std::find_if(history.begin(), history.end(),
                     [&entry](const std::string& s) {
                       return sameServer(s, entry);
                     }) == history.end())
      history.push_back(entry);
  }

  if (ferror(f)) {
    int err = errno;
    fclose(f);
    throw core::posix_error(
      core::format(_("Failed to read line %d in file \"%s\""),
                   lineNr + 1, path.c_str()), err);
  }

  fclose(f);

  return history;
}

static void saveHistory(const std::list<std::string>& history)
{
  std::string path = historyPath();
  size_t count;
  FILE* f;

  f = fopen(path.c_str(), "w");
  if (!f)
    throw core::posix_error(
      core::format(_("Could not open \"%s\""), path.c_str()), errno);

  count = 0;
  for (const std::string& entry : history) {
    if (++count > SERVER_HISTORY_SIZE)
      break;
    fprintf(f, "%s\n", entry.c_str());
  }

  fclose(f);
}

//////////////////////////////// Window ////////////////////////////////

@interface ConnectWindowController : NSWindowController <NSWindowDelegate>
@property (copy) void (^handler)(const char* server);
@end

// We only ever have one of these
static ConnectWindowController* controller;

@implementation ConnectWindowController {
  NSComboBox* _server;
  NSButton* _connect;
  std::list<std::string> _history;
}

- (NSButton*)button:(const char*)title action:(SEL)action
{
  NSButton* button = [NSButton buttonWithTitle:toNSString(title)
                                        target:self action:action];
  [button.widthAnchor constraintGreaterThanOrEqualToConstant:85].active = YES;
  return button;
}

- (instancetype)initWithServer:(const char*)server
{
  NSWindow* window;
  NSTextField* label;
  NSButton* cancel;
  NSStackView *row, *config, *buttons, *stack;

  window = [[NSWindow alloc]
    initWithContentRect:NSMakeRect(0, 0, 460, 130)
              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                        NSWindowStyleMaskMiniaturizable
                backing:NSBackingStoreBuffered defer:NO];
  self = [super initWithWindow:window];
  if (self == nil)
    return nil;

  window.title = @"TigerVNC";
  window.releasedWhenClosed = NO;
  window.delegate = self;

  label = [NSTextField labelWithString:toNSString(_("VNC server:"))];
  _server = [[NSComboBox alloc] init];
  _server.completes = YES;
  _server.numberOfVisibleItems = 10;
  _server.stringValue = toNSString(server);
  _server.placeholderString = @"host:1";
  _server.accessibilityLabel = label.stringValue;
  [_server setContentHuggingPriority:1
    forOrientation:NSLayoutConstraintOrientationHorizontal];
  row = [NSStackView stackViewWithViews:@[label, _server]];

  config = [NSStackView stackViewWithViews:@[
    [self button:_("Options...") action:@selector(showOptions:)],
    [self button:_("Load...") action:@selector(load:)],
    [self button:_("Save as...") action:@selector(saveAs:)]]];

  cancel = [self button:_("Cancel") action:@selector(cancel:)];
  cancel.keyEquivalent = @"\e";
  _connect = [self button:_("Connect") action:@selector(connect:)];
  _connect.keyEquivalent = @"\r";
  buttons = [[NSStackView alloc] init];
  [buttons addView:cancel inGravity:NSStackViewGravityTrailing];
  [buttons addView:_connect inGravity:NSStackViewGravityTrailing];

  stack = [NSStackView stackViewWithViews:@[row, config, buttons]];
  stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  stack.alignment = NSLayoutAttributeLeading;
  stack.spacing = 14;
  stack.edgeInsets = NSEdgeInsetsMake(20, 20, 20, 20);
  [row.widthAnchor constraintEqualToAnchor:stack.widthAnchor
                                  constant:-40].active = YES;
  [buttons.widthAnchor constraintEqualToAnchor:row.widthAnchor].active = YES;
  [stack.widthAnchor constraintEqualToConstant:460].active = YES;
  window.contentView = stack;
  window.initialFirstResponder = _server;
  [window setContentSize:stack.fittingSize];
  [window center];

  return self;
}

- (void)loadHistory
{
  try {
    _history = loadHistory();
  } catch (std::exception& e) {
    vlog.error("%s", e.what());
    showError(core::format(_("Unable to load the server history:\n\n%s"),
                           e.what()).c_str());
  }
  for (const std::string& entry : _history)
    [_server addItemWithObjectValue:toNSString(entry)];
}

- (std::string)server
{
  NSString* text = [_server.stringValue stringByTrimmingCharactersInSet:
    NSCharacterSet.whitespaceAndNewlineCharacterSet];
  return text.UTF8String;
}

- (void)showOptions:(id)sender
{
  (void)sender;
  showSettingsWindow();
}

static NSArray<UTType*>* configTypes()
{
  UTType* type = [UTType typeWithFilenameExtension:@"tigervnc"];
  return type ? @[type] : @[];
}

- (void)load:(id)sender
{
  NSOpenPanel* panel = [NSOpenPanel openPanel];

  (void)sender;

  panel.message = toNSString(_("Select a TigerVNC configuration file"));
  panel.allowedContentTypes = configTypes();
  // Older versions didn't force any particular name
  panel.allowsOtherFileTypes = YES;
  [panel beginSheetModalForWindow:self.window
                completionHandler:^(NSModalResponse response) {
    if (response == NSModalResponseOK)
      [self loadFile:panel.URL.path];
  }];
}

- (void)loadFile:(NSString*)path
{
  try {
    _server.stringValue =
      toNSString(loadViewerParameters(path.fileSystemRepresentation));
  } catch (std::exception& e) {
    vlog.error("%s", e.what());
    showError(core::format(_("Unable to load the specified configuration "
                             "file:\n\n%s"), e.what()).c_str());
  }
}

- (void)saveAs:(id)sender
{
  NSSavePanel* panel = [NSSavePanel savePanel];

  (void)sender;

  panel.message = toNSString(_("Save the TigerVNC configuration to file"));
  panel.allowedContentTypes = configTypes();
  // This asks before overwriting anything
  [panel beginSheetModalForWindow:self.window
                completionHandler:^(NSModalResponse response) {
    if (response == NSModalResponseOK)
      [self saveFile:panel.URL.path];
  }];
}

- (void)saveFile:(NSString*)path
{
  try {
    saveViewerParameters(path.fileSystemRepresentation,
                         self.server.c_str());
  } catch (std::exception& e) {
    vlog.error("%s", e.what());
    showError(core::format(_("Unable to save the specified configuration "
                             "file:\n\n%s"), e.what()).c_str());
  }
}

- (void)cancel:(id)sender
{
  (void)sender;
  [self.window performClose:nil];
}

- (void)windowWillClose:(NSNotification*)notification
{
  (void)notification;
  // Nothing left to do if the user didn't want to connect
  if (self.handler != nil)
    [NSApp terminate:nil];
}

- (void)connect:(id)sender
{
  void (^handler)(const char*);
  std::string server;

  (void)sender;

  // Make sure we have everything that has been typed
  [self.window makeFirstResponder:nil];

  server = self.server;
  if (server.empty()) {
    NSBeep();
    [self.window makeFirstResponder:_server];
    return;
  }

  if (server.size() >= VNCSERVERNAMELEN) {
    showError(_("Line too long"));
    return;
  }

  try {
    saveViewerParameters(nullptr, server.c_str());
  } catch (std::exception& e) {
    vlog.error("%s", e.what());
    showError(core::format(_("Unable to save the default configuration:\n\n%s"),
                           e.what()).c_str());
  }

  // Avoid duplicates in the history
  _history.remove(server);
  _history.push_front(server);

  try {
    saveHistory(_history);
  } catch (std::exception& e) {
    vlog.error("%s", e.what());
    showError(core::format(_("Unable to save the server history:\n\n%s"),
                           e.what()).c_str());
  }

  handler = self.handler;
  self.handler = nil;
  [self.window close];
  controller = nil;

  handler(server.c_str());
}

@end

void showConnectWindow(const char* server,
                       void (^handler)(const char* server))
{
  controller = [[ConnectWindowController alloc] initWithServer:server];
  controller.handler = handler;
  [controller showWindow:nil];
  [NSApp activateIgnoringOtherApps:YES];
  [controller loadHistory];
}
