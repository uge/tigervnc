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

#import <Cocoa/Cocoa.h>

#include <assert.h>
#include <ctype.h>
#include <errno.h>
#include <locale.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#include <core/Exception.h>
#include <core/LogWriter.h>
#include <core/Logger_stdio.h>
#include <core/Timer.h>
#include <core/xdgdirs.h>

#include <network/TcpSocket.h>

#include "../i18n.h"
#include "../parameters.h"
#include "../vncviewer.h"

#include "CConn.h"
#include "ConnectWindow.h"
#include "Prompts.h"
#include "SessionWindow.h"
#include "SettingsWindow.h"
#include "app.h"
#include "util.h"

static core::LogWriter vlog("main");

static char vncServerName[VNCSERVERNAMELEN] = { '\0' };
static char defaultServerName[VNCSERVERNAMELEN] = { '\0' };

// The current connection, if any. There is never more than one, as
// new connections are started as new processes.
static CConn* connection = nullptr;
static bool exitConnection = false;
static bool restartConnection = false;
static bool listened = false;
static std::string exitError;
static bool fatalError = false;

static const char *about_text()
{
  static char buffer[1024];

  // This is used in multiple places with potentially different
  // encodings, so we need to make sure we get a fresh string every
  // time.
  snprintf(buffer, sizeof(buffer),
           _("TigerVNC v%s\n"
             "Built on: %s\n"
             "Copyright (C) 1999-%d TigerVNC team and many others (see README.rst)\n"
             "See https://www.tigervnc.org for information on TigerVNC."),
           PACKAGE_VERSION, BUILD_TIMESTAMP, 2026);

  return buffer;
}


static void startConnection(network::Socket* sock);

static void endConnection()
{
  std::string error;

  // Someone else might already have handled this, or we might not be
  // finished yet, in which case we'll get another request later
  if (!exitConnection || (connection == nullptr) ||
      connection->isProcessing())
    return;

  delete connection;
  connection = nullptr;

  error = exitError;
  exitError.clear();

  if (restartConnection && error.empty()) {
    restartConnection = false;
    startConnection(nullptr);
    return;
  }

  if (!error.empty()) {
    if (!fatalError && reconnectOnError && !listened) {
      if (askReconnect(error.c_str())) {
        startConnection(nullptr);
        return;
      }
    } else if (alertOnFatalError) {
      showError(error.c_str());
    }
  }

  [NSApp terminate:nil];
}

static void scheduleEnd()
{
  exitConnection = true;

  // We can be called from deep inside the connection, so we cannot do any
  // clean up until later
  CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes,
                        ^{ endConnection(); });
  CFRunLoopWakeUp(CFRunLoopGetMain());
}

static void setError(const char* error, va_list ap)
{
  char buffer[1024];

  // Prioritise the first error we get as that is probably the most
  // relevant one.
  if (!exitError.empty())
    return;

  vsnprintf(buffer, sizeof(buffer), error, ap);
  exitError = buffer;
}

void abort_vncviewer(const char *error, ...)
{
  va_list ap;

  fatalError = true;

  va_start(ap, error);
  setError(error, ap);
  va_end(ap);

  if (connection != nullptr) {
    scheduleEnd();
    return;
  }

  if (alertOnFatalError)
    showError(exitError.c_str());
  exit(EXIT_FAILURE);
}

void abort_connection(const char *error, ...)
{
  va_list ap;

  va_start(ap, error);
  setError(error, ap);
  va_end(ap);

  scheduleEnd();
}

void abort_connection_with_unexpected_error(const std::exception &e) {
  abort_connection(_("An unexpected error occurred when communicating "
                     "with the server:\n\n%s"), e.what());
}

void disconnect()
{
  scheduleEnd();
}

void reconnect()
{
  restartConnection = true;
  scheduleEnd();
}

bool should_disconnect()
{
  return exitConnection;
}

void about_vncviewer()
{
  [NSApp orderFrontStandardAboutPanelWithOptions:@{
    NSAboutPanelOptionCredits:
      [[NSAttributedString alloc] initWithString:toNSString(about_text())]
  }];
}

void options_changed()
{
  if (connection != nullptr)
    connection->handleOptions();
}

void remember_zoom()
{
  // Everything else is only saved when connecting, so leave all other
  // settings alone
  NSString* const identifier = @"TigerVNC Configuration file Version 1.0";
  NSMutableArray<NSString*>* lines = [NSMutableArray array];
  const char* configDir;
  NSString *path, *contents;
  NSError* error;

  configDir = core::getvncconfigdir();
  if (configDir == nullptr)
    return;
  path = [toNSString(configDir)
    stringByAppendingPathComponent:@"default.tigervnc"].
      stringByResolvingSymlinksInPath;

  error = nil;
  if ([NSFileManager.defaultManager fileExistsAtPath:path]) {
    contents = [NSString stringWithContentsOfFile:path
                                         encoding:NSUTF8StringEncoding
                                            error:&error];
    // Never risk destroying something we don't understand
    if (![contents hasPrefix:identifier]) {
      vlog.error(_("Unable to save the default configuration:\n\n%s"),
                 error ? error.localizedDescription.UTF8String
                       : path.UTF8String);
      return;
    }
  } else {
    contents = [identifier stringByAppendingString:@"\n\n"];
  }

  for (NSString* line in [contents componentsSeparatedByString:@"\n"]) {
    NSString* lower = line.lowercaseString;
    if (![lower hasPrefix:@"zoom="] && ![lower hasPrefix:@"hidpimode="])
      [lines addObject:line];
  }
  while ((lines.count > 0) && (lines.lastObject.length == 0))
    [lines removeLastObject];
  if (!zoom.isDefault())
    [lines addObject:[@"Zoom=" stringByAppendingString:
                       toNSString((const char*)zoom)]];
  [lines addObject:@""];

  if (![[lines componentsJoinedByString:@"\n"]
        writeToFile:path atomically:YES encoding:NSUTF8StringEncoding
              error:&error])
    vlog.error(_("Unable to save the default configuration:\n\n%s"),
               error.localizedDescription.UTF8String);
}

static void startConnection(network::Socket* sock)
{
  exitConnection = false;
  connection = new CConn();
  connection->connect(vncServerName, sock);
}

static const char* getlocaledir()
{
  CFBundleRef bundle;
  CFURLRef localeurl;
  CFStringRef localestr;
  Boolean ret;

  static char localebuf[PATH_MAX];

  bundle = CFBundleGetMainBundle();
  if (bundle == nullptr)
    return nullptr;

  localeurl = CFBundleCopyResourceURL(bundle, CFSTR("locale"),
                                      nullptr, nullptr);
  if (localeurl == nullptr)
    return nullptr;

  localestr = CFURLCopyFileSystemPath(localeurl, kCFURLPOSIXPathStyle);

  CFRelease(localeurl);

  ret = CFStringGetCString(localestr, localebuf, sizeof(localebuf),
                           kCFStringEncodingUTF8);
  if (!ret)
    return nullptr;

  return localebuf;
}

static void usage(const char *programName)
{
  fprintf(stderr, _(
          "\n"
          "Usage: %s [parameters] [host][:displayNum]\n"
          "       %s [parameters] [host][::port]\n"
          "       %s [parameters] [unix socket]\n"
          "       %s [parameters] -listen [port]\n"
          "       %s [parameters] [.tigervnc file]\n"),
          programName, programName,
          programName,
          programName, programName);

  fprintf(stderr, _("\n"
          "Parameters can be turned on with -<param> or off with -<param>=0\n"
          "Parameters which take a value can be specified as "
          "-<param> <value>\n"
          "Other valid forms are <param>=<value> -<param>=<value> "
          "--<param>=<value>\n"
          "Parameter names are case-insensitive.  The parameters are:\n\n"));
  core::Configuration::listParams(79, 14);

  exit(1);
}

static void
potentiallyLoadConfigurationFile(const char *filename)
{
  const bool hasPathSeparator = (strchr(filename, '/') != nullptr ||
                                 (strchr(filename, '\\')) != nullptr);

  if (hasPathSeparator) {
    struct stat sb;

    // This might be a UNIX socket, we need to check
    if (stat(filename, &sb) == -1) {
      // Some access problem; let loadViewerParameters() deal with it...
    } else {
      if ((sb.st_mode & S_IFMT) == S_IFSOCK)
        return;
    }

    try {
      const char* newServerName;
      newServerName = loadViewerParameters(filename);
      // This might be empty, but we still need to clear it so we
      // don't try to connect to the filename
      strncpy(vncServerName, newServerName, VNCSERVERNAMELEN-1);
      vncServerName[VNCSERVERNAMELEN-1] = '\0';
    } catch (std::exception& e) {
      vlog.error("%s", e.what());
      abort_vncviewer(_("Unable to load the specified configuration "
                        "file:\n\n%s"), e.what());
    }
  }
}

static void
migrateDeprecatedOptions()
{
  if (fullScreenAllMonitors) {
    vlog.info(_("FullScreenAllMonitors is deprecated, set FullScreenMode to 'all' instead"));

    fullScreenMode.setParam("all");
  }
  if (dotWhenNoCursor) {
    vlog.info(_("DotWhenNoCursor is deprecated, set AlwaysCursor to 1 and CursorType to 'Dot' instead"));

    alwaysCursor.setParam(true);
    cursorType.setParam("Dot");
  }
}

static void
create_base_dirs()
{
  const char *dir;

  dir = core::getvncconfigdir();
  if (dir == nullptr) {
    vlog.error(_("Could not determine VNC config directory path"));
    return;
  }

  const char *dotdir = strrchr(dir, '.');
  if (dotdir != nullptr && strcmp(dotdir, ".vnc") == 0)
    vlog.info(_("~/.vnc is deprecated, please consult 'man vncviewer' for paths to migrate to."));

  if (core::mkdir_p(dir, 0755) == -1) {
    if (errno != EEXIST)
      vlog.error(_("Could not create VNC config directory \"%s\": %s"),
                 dir, strerror(errno));
  }

  dir = core::getvncdatadir();
  if (dir == nullptr) {
    vlog.error(_("Could not determine VNC data directory path"));
    return;
  }

  if (core::mkdir_p(dir, 0755) == -1) {
    if (errno != EEXIST)
      vlog.error(_("Could not create VNC data directory \"%s\": %s"),
                 dir, strerror(errno));
  }

  dir = core::getvncstatedir();
  if (dir == nullptr) {
    vlog.error(_("Could not determine VNC state directory path"));
    return;
  }

  if (core::mkdir_p(dir, 0755) == -1) {
    if (errno != EEXIST)
      vlog.error(_("Could not create VNC state directory \"%s\": %s"),
                 dir, strerror(errno));
  }
}

static void
createTunnel(const char *gatewayHost, const char *remoteHost,
             int remotePort, int localPort)
{
  const char *cmd = getenv("VNC_VIA_CMD");
  char *cmd2, *percent;
  char lport[10], rport[10];
  sprintf(lport, "%d", localPort);
  sprintf(rport, "%d", remotePort);
  setenv("G", gatewayHost, 1);
  setenv("H", remoteHost, 1);
  setenv("R", rport, 1);
  setenv("L", lport, 1);
  if (!cmd)
    cmd = "/usr/bin/ssh -f -L \"$L\":\"$H\":\"$R\" \"$G\" sleep 20";
  /* Compatibility with TigerVNC's method. */
  cmd2 = strdup(cmd);
  while ((percent = strchr(cmd2, '%')) != nullptr)
    *percent = '$';
  int res = system(cmd2);
  if (res != 0)
    fprintf(stderr, "Failed to create tunnel: '%s' returned %d\n", cmd2, res);
  free(cmd2);
}

static void mktunnel()
{
  const char *gatewayHost;
  std::string remoteHost;
  int localPort = network::findFreeTcpPort();
  int remotePort;

  network::getHostAndPort(vncServerName, &remoteHost, &remotePort);
  snprintf(vncServerName, VNCSERVERNAMELEN, "localhost::%d", localPort);
  vncServerName[VNCSERVERNAMELEN - 1] = '\0';
  gatewayHost = (const char*)via;
  createTunnel(gatewayHost, remoteHost.c_str(), remotePort, localPort);
}

// Waits for a server to connect to us, without blocking the main thread
static void startListening()
{
  std::string service(vncServerName);

  listened = true;

  dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
    std::list<network::SocketListener*> listeners;
    network::Socket* sock = nullptr;
    std::string error;

    try {
      int port = 5500;
      if (isdigit(service.c_str()[0]))
        port = atoi(service.c_str());

      createTcpListeners(&listeners, nullptr, port);
      if (listeners.empty())
        throw std::runtime_error(_("Unable to listen for incoming connections"));

      vlog.info(_("Listening on port %d"), port);

      /* Wait for a connection */
      while (sock == nullptr) {
        fd_set rfds;
        FD_ZERO(&rfds);
        for (network::SocketListener* listener : listeners)
          FD_SET(listener->getFd(), &rfds);

        int n = select(FD_SETSIZE, &rfds, nullptr, nullptr, nullptr);
        if (n < 0) {
          if (errno == EINTR)
            continue;
          throw core::socket_error("select", errno);
        }

        for (network::SocketListener* listener : listeners) {
          if (FD_ISSET(listener->getFd(), &rfds)) {
            sock = listener->accept();
            if (sock)
              break;
          }
        }
      }
    } catch (std::exception& e) {
      error = e.what();
    }

    for (network::SocketListener* listener : listeners)
      delete listener;

    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
      if (sock == nullptr) {
        vlog.error("%s", error.c_str());
        abort_vncviewer(_("Failure waiting for incoming VNC connection:\n\n%s"),
                        error.c_str());
        return;
      }
      startConnection(sock);
    });
    CFRunLoopWakeUp(CFRunLoopGetMain());
  });
}

// Connects to the server we've been told to
static void startSession()
{
  if (strlen(via) > 0) {
    try {
      mktunnel();
    } catch (std::exception& e) {
      vlog.error("%s", e.what());
      abort_vncviewer(_("Failure setting up encrypted tunnel:\n\n%s"), e.what());
    }
  }

  startConnection(nullptr);
}

static void startViewer()
{
  // Check if the server name in reality is a configuration file
  potentiallyLoadConfigurationFile(vncServerName);

  migrateDeprecatedOptions();

  create_base_dirs();

  /* Specifying -via and -listen together is nonsense */
  if (listenMode && strlen(via) > 0) {
    // TRANSLATORS: "Parameters" are command line arguments, or settings
    // from a file or the Windows registry.
    vlog.error(_("Parameters -listen and -via are incompatible"));
    abort_vncviewer(_("Parameters -listen and -via are incompatible"));
    return; /* Not reached */
  }

  if (listenMode) {
    startListening();
    return;
  }

  if (vncServerName[0] == '\0') {
    showConnectWindow(defaultServerName, ^(const char* server) {
      strncpy(vncServerName, server, VNCSERVERNAMELEN-1);
      vncServerName[VNCSERVERNAMELEN-1] = '\0';
      startSession();
    });
    return;
  }

  startSession();
}

// Every connection has a process of its own
static void startNewConnection()
{
  NSBundle* bundle = NSBundle.mainBundle;

  if ([bundle.bundlePath hasSuffix:@".app"]) {
    NSWorkspaceOpenConfiguration* config =
      [NSWorkspaceOpenConfiguration configuration];
    config.createsNewApplicationInstance = YES;
    [NSWorkspace.sharedWorkspace
      openApplicationAtURL:bundle.bundleURL configuration:config
      completionHandler:^(NSRunningApplication* app, NSError* error) {
        if (app == nil)
          vlog.error(_("Error starting new connection: %s"),
                     error.localizedDescription.UTF8String);
      }];
  } else {
    NSError* error = nil;
    if (![NSTask launchedTaskWithExecutableURL:bundle.executableURL
                                     arguments:@[] error:&error
                            terminationHandler:nil])
      vlog.error(_("Error starting new connection: %s"),
                 error.localizedDescription.UTF8String);
  }
}

@interface AppDelegate : NSObject <NSApplicationDelegate>
@end

@implementation AppDelegate

- (void)applicationDidFinishLaunching:(NSNotification*)notification
{
  (void)notification;
  startViewer();
}

- (void)applicationWillTerminate:(NSNotification*)notification
{
  (void)notification;
  // Try to give the server a clean disconnect
  if ((connection != nullptr) && !connection->isProcessing()) {
    delete connection;
    connection = nullptr;
  }
}

- (BOOL)applicationSupportsSecureRestorableState:(NSApplication*)app
{
  (void)app;
  return YES;
}

- (void)showAbout:(id)sender
{
  (void)sender;
  about_vncviewer();
}

- (void)showSettings:(id)sender
{
  (void)sender;
  showSettingsWindow();
}

- (void)newConnection:(id)sender
{
  (void)sender;
  startNewConnection();
}

@end

static NSMenu* addMenu(NSMenu* bar, NSString* title)
{
  NSMenuItem* item = [bar addItemWithTitle:title action:nil
                             keyEquivalent:@""];
  item.submenu = [[NSMenu alloc] initWithTitle:title];
  return item.submenu;
}

static void createMenus()
{
  NSMenu *bar, *menu;

  bar = [[NSMenu alloc] init];

  menu = addMenu(bar, @"TigerVNC");
  [menu addItemWithTitle:toNSString(_("About TigerVNC"))
                  action:@selector(showAbout:) keyEquivalent:@""];
  [menu addItem:NSMenuItem.separatorItem];
  [menu addItemWithTitle:toNSString(_("Options..."))
                  action:@selector(showSettings:) keyEquivalent:@","];
  [menu addItem:NSMenuItem.separatorItem];
  [menu addItemWithTitle:toNSString(_("Hide TigerVNC"))
                  action:@selector(hide:) keyEquivalent:@"h"];
  [menu addItemWithTitle:toNSString(_("Hide Others"))
                  action:@selector(hideOtherApplications:)
           keyEquivalent:@""];
  [menu addItemWithTitle:toNSString(_("Show All"))
                  action:@selector(unhideAllApplications:)
           keyEquivalent:@""];
  [menu addItem:NSMenuItem.separatorItem];
  [menu addItemWithTitle:toNSString(_("Quit"))
                  action:@selector(terminate:) keyEquivalent:@"q"];

  menu = addMenu(bar, toNSString(_("File")));
  [menu addItemWithTitle:toNSString(_("New Connection"))
                  action:@selector(newConnection:) keyEquivalent:@"n"];
  [menu addItem:NSMenuItem.separatorItem];
  [menu addItemWithTitle:toNSString(_("Close"))
                  action:@selector(performClose:) keyEquivalent:@"w"];

  // Only for our own windows, as the session gets these keys first
  menu = addMenu(bar, toNSString(_("Edit")));
  [menu addItemWithTitle:toNSString(_("Undo"))
                  action:@selector(undo:) keyEquivalent:@"z"];
  [menu addItemWithTitle:toNSString(_("Redo"))
                  action:@selector(redo:) keyEquivalent:@"Z"];
  [menu addItem:NSMenuItem.separatorItem];
  [menu addItemWithTitle:toNSString(_("Cut"))
                  action:@selector(cut:) keyEquivalent:@"x"];
  [menu addItemWithTitle:toNSString(_("Copy"))
                  action:@selector(copy:) keyEquivalent:@"c"];
  [menu addItemWithTitle:toNSString(_("Paste"))
                  action:@selector(paste:) keyEquivalent:@"v"];
  [menu addItemWithTitle:toNSString(_("Select All"))
                  action:@selector(selectAll:) keyEquivalent:@"a"];

  menu = addMenu(bar, toNSString(_("View")));
  addZoomMenuItems(menu, false);

  menu = addMenu(bar, toNSString(_("Session")));
  addSessionMenuItems(menu, false);

  menu = addMenu(bar, toNSString(_("Window")));
  [menu addItemWithTitle:toNSString(_("Minimize"))
                  action:@selector(performMiniaturize:) keyEquivalent:@"m"];
  [menu addItemWithTitle:toNSString(_("Zoom"))
                  action:@selector(performZoom:) keyEquivalent:@""];
  NSApp.windowsMenu = menu;

  NSApp.mainMenu = bar;
}

// Integrates the timers of the common code with the run loop
static void setupTimers()
{
  static CFRunLoopTimerRef timer;
  CFRunLoopObserverRef observer;

  timer = CFRunLoopTimerCreateWithHandler(nullptr, DBL_MAX, DBL_MAX, 0, 0,
    ^(CFRunLoopTimerRef) { core::Timer::checkTimeouts(); });
  CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);

  observer = CFRunLoopObserverCreateWithHandler(nullptr,
    kCFRunLoopBeforeWaiting, true, 0,
    ^(CFRunLoopObserverRef, CFRunLoopActivity) {
      int next = core::Timer::getNextTimeout();
      CFRunLoopTimerSetNextFireDate(timer, next < 0 ? DBL_MAX :
        CFAbsoluteTimeGetCurrent() + next / 1000.0);
      if (connection != nullptr)
        connection->checkWrite();
    });
  CFRunLoopAddObserver(CFRunLoopGetMain(), observer, kCFRunLoopCommonModes);
  CFRelease(observer);
}

static void setupSignals()
{
  // Dispatch sources let us do a proper clean up
  static NSMutableArray* sources = [NSMutableArray array];

  for (int sig : { SIGHUP, SIGINT, SIGTERM }) {
    dispatch_source_t source;
    signal(sig, SIG_IGN);
    source = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, sig, 0,
                                    dispatch_get_main_queue());
    dispatch_source_set_event_handler(source, ^{
      vlog.info(_("Termination signal %d has been received. TigerVNC will now exit."), sig);
      exit(1);
    });
    dispatch_resume(source);
    [sources addObject:source];
  }
}

int main(int argc, char** argv)
{
  const char *localedir;

  setlocale(LC_ALL, "");

  localedir = getlocaledir();
  if (localedir == nullptr)
    fprintf(stderr, "Failed to determine locale directory\n");
  else
    bindtextdomain(PACKAGE_NAME, localedir);
  textdomain(PACKAGE_NAME);

  // Write about text to console, still using normal locale codeset
  fprintf(stderr,"\n%s\n", about_text());

  // AppKit wants everything in UTF-8
  bind_textdomain_codeset(PACKAGE_NAME, "UTF-8");
  bind_textdomain_codeset("libc", "UTF-8");

  core::initStdIOLoggers();
  core::initFileLogger("/tmp/vncviewer.log");
  core::LogWriter::setLogParams("*:stderr:30");

  /* Load the default parameter settings */
  try {
    const char* configServerName;
    configServerName = loadViewerParameters(nullptr);
    if (configServerName != nullptr) {
      strncpy(defaultServerName, configServerName, VNCSERVERNAMELEN-1);
      defaultServerName[VNCSERVERNAMELEN-1] = '\0';
    }
  } catch (std::exception& e) {
    vlog.error("%s", e.what());
  }

  for (int i = 1; i < argc;) {
    int ret;

    ret = core::Configuration::handleParamArg(argc, argv, i);
    if (ret > 0) {
      i += ret;
      continue;
    }

    if (strcmp(argv[i], "-h") == 0 ||
        strcmp(argv[i], "--help") == 0) {
      usage(argv[0]);
    }

    if (strcmp(argv[i], "-v") == 0 ||
        strcmp(argv[i], "--version") == 0) {
      /* We already print version on every start */
      return 0;
    }

    if (argv[i][0] == '-') {
      fprintf(stderr, "\n");
      fprintf(stderr, _("%s: Unrecognized option '%s'\n"),
              argv[0], argv[i]);
      fprintf(stderr, _("See '%s --help' for more information.\n"),
              argv[0]);
      exit(1);
    }

    if (vncServerName[0] != '\0') {
      fprintf(stderr, "\n");
      fprintf(stderr, _("%s: Extra argument '%s'\n"), argv[0], argv[i]);
      fprintf(stderr, _("See '%s --help' for more information.\n"),
              argv[0]);
      exit(0);
    }

    strncpy(vncServerName, argv[i], VNCSERVERNAMELEN);
    vncServerName[VNCSERVERNAMELEN - 1] = '\0';
    i++;
  }

  @autoreleasepool {
    static AppDelegate* delegate;

    [NSApplication sharedApplication];
    NSApp.activationPolicy = NSApplicationActivationPolicyRegular;
    delegate = [[AppDelegate alloc] init];
    NSApp.delegate = delegate;

    createMenus();
    setupTimers();
    setupSignals();

    [NSApp run];
  }

  return 0;
}
