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

#include <stdlib.h>

#include <list>
#include <set>
#include <vector>

#import <Cocoa/Cocoa.h>

#include <core/string.h>

#include <rfb/CConnection.h>
#include <rfb/Security.h>
#include <rfb/SecurityClient.h>
#ifdef HAVE_GNUTLS
#include <rfb/CSecurityTLS.h>
#endif
#include <rfb/encodings.h>

#include "../ShortcutHandler.h"
#include "../i18n.h"
#include "../parameters.h"

#include "Keychain.h"
#include "Prompts.h"
#include "SettingsWindow.h"
#include "app.h"
#include "util.h"

static const int ENCODINGS[] = {
  rfb::encodingTight, rfb::encodingJPEG, rfb::encodingZRLE,
  rfb::encodingHextile,
#ifdef HAVE_H264
  rfb::encodingH264,
#endif
  rfb::encodingRaw,
};

static const unsigned MODIFIERS[] = {
  ShortcutHandler::Control, ShortcutHandler::Shift,
  ShortcutHandler::Alt, ShortcutHandler::Super,
};

static const int ZOOMS[] = { 50, 75, 100, 125, 150, 175, 200, 250, 300, 400 };

static NSString* zoomTitle(double percent)
{
  if (percent == 100)
    return [toNSString(_("Actual Pixels")) stringByAppendingString:@" (100%)"];
  return [NSString stringWithFormat:@"%g%%", percent];
}

@interface SettingsWindowController : NSWindowController
@end

static SettingsWindowController* controller;

@implementation SettingsWindowController {
  NSTabView* _tabs;

  // Compression
  NSButton *_autoSelect, *_jpeg, *_customCompression;
  NSPopUpButton *_encoding, *_colour, *_compressLevel, *_qualityLevel;

  // Security
  NSButton *_encNone, *_encTLS, *_encX509, *_encRSAAES;
  NSButton *_authNone, *_authVnc, *_authPlain;
  NSTextField *_ca, *_crl;

  // Input
  NSButton *_viewOnly, *_emulateMB, *_alwaysCursor, *_systemKeys;
  NSButton *_acceptClipboard, *_sendClipboard;
  NSPopUpButton* _cursorType;

  // Keyboard shortcuts
  NSMutableArray<NSButton*>* _modifiers;
  NSTextField* _shortcutHelp;

  // Display
  NSPopUpButton *_zoom, *_displayMode;
  NSMutableArray<NSButton*>* _monitors;
  NSButton* _remoteResize;

  // Miscellaneous
  NSButton *_shared, *_reconnect;

  // Saved passwords
  NSButton *_useKeychain, *_forget, *_forgetAll;
  NSPopUpButton* _savedServers;
}

/////////////////////////////// Layout /////////////////////////////////

- (NSButton*)check:(const char*)title
{
  return [NSButton checkboxWithTitle:toNSString(title) target:self
                              action:@selector(updateState:)];
}

- (NSPopUpButton*)popup:(NSArray<NSString*>*)titles
{
  NSPopUpButton* popup = [[NSPopUpButton alloc] init];
  [popup addItemsWithTitles:titles];
  popup.target = self;
  popup.action = @selector(updateState:);
  return popup;
}

- (NSPopUpButton*)levels
{
  NSMutableArray* titles = [NSMutableArray array];
  for (int i = 0; i <= 9; i++)
    [titles addObject:@(i).stringValue];
  return [self popup:titles];
}

static NSTextField* header(const char* title)
{
  NSTextField* label = [NSTextField labelWithString:toNSString(title)];
  label.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
  return label;
}

static NSView* labelled(const char* title, NSView* control)
{
  NSTextField* label = [NSTextField labelWithString:toNSString(title)];
  control.accessibilityLabel = label.stringValue;
  return [NSStackView stackViewWithViews:@[label, control]];
}

static NSTextField* pathField()
{
  NSTextField* field = [[NSTextField alloc] init];
  [field.widthAnchor constraintEqualToConstant:300].active = YES;
  field.usesSingleLineMode = YES;
  return field;
}

- (void)addTab:(const char*)title views:(NSArray<NSView*>*)views
{
  NSTabViewItem* item = [[NSTabViewItem alloc] init];
  NSStackView* stack = [NSStackView stackViewWithViews:views];
  NSView* page = [[NSView alloc] init];

  stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  stack.alignment = NSLayoutAttributeLeading;
  stack.spacing = 8;
  // Some extra space before each new section
  for (NSUInteger i = 1; i < views.count; i++) {
    if ([views[i] isKindOfClass:[NSTextField class]] &&
        ([((NSTextField*)views[i]).font.fontDescriptor symbolicTraits] &
         NSFontDescriptorTraitBold))
      [stack setCustomSpacing:18 afterView:views[i-1]];
  }

  stack.translatesAutoresizingMaskIntoConstraints = NO;
  [page addSubview:stack];
  [NSLayoutConstraint activateConstraints:@[
    [stack.topAnchor constraintEqualToAnchor:page.topAnchor constant:16],
    [stack.leadingAnchor constraintEqualToAnchor:page.leadingAnchor
                                        constant:20],
    [stack.trailingAnchor
      constraintLessThanOrEqualToAnchor:page.trailingAnchor constant:-20],
    [stack.bottomAnchor
      constraintLessThanOrEqualToAnchor:page.bottomAnchor constant:-16],
  ]];

  item.label = toNSString(title);
  item.view = page;
  [_tabs addTabViewItem:item];
}

- (instancetype)init
{
  NSWindow* window;
  NSButton *ok, *cancel;
  NSStackView *buttons, *stack;

  window = [[NSWindow alloc]
    initWithContentRect:NSMakeRect(0, 0, 640, 480)
              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                backing:NSBackingStoreBuffered defer:NO];
  self = [super initWithWindow:window];
  if (self == nil)
    return nil;

  window.title = toNSString(_("TigerVNC options"));
  window.releasedWhenClosed = NO;
  // Has to be reachable when the session is in full screen
  window.collectionBehavior =
    NSWindowCollectionBehaviorFullScreenAuxiliary |
    NSWindowCollectionBehaviorMoveToActiveSpace;

  _tabs = [[NSTabView alloc] init];
  [self createDisplay];
  [self createInput];
  [self createShortcuts];
  [self createCompression];
  [self createSecurity];
  [self createMisc];

  cancel = [NSButton buttonWithTitle:toNSString(_("Cancel")) target:self
                              action:@selector(cancel:)];
  cancel.keyEquivalent = @"\e";
  ok = [NSButton buttonWithTitle:toNSString(_("OK")) target:self
                          action:@selector(ok:)];
  ok.keyEquivalent = @"\r";
  for (NSButton* button in @[cancel, ok])
    [button.widthAnchor
      constraintGreaterThanOrEqualToConstant:85].active = YES;
  buttons = [[NSStackView alloc] init];
  [buttons addView:cancel inGravity:NSStackViewGravityTrailing];
  [buttons addView:ok inGravity:NSStackViewGravityTrailing];

  stack = [NSStackView stackViewWithViews:@[_tabs, buttons]];
  stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  stack.edgeInsets = NSEdgeInsetsMake(16, 16, 16, 16);
  [_tabs.widthAnchor constraintGreaterThanOrEqualToConstant:600].active = YES;
  [_tabs.heightAnchor constraintGreaterThanOrEqualToConstant:400].active = YES;
  [buttons.widthAnchor constraintEqualToAnchor:_tabs.widthAnchor].active = YES;
  window.contentView = stack;
  [window setContentSize:stack.fittingSize];
  [window center];

  return self;
}

- (void)createDisplay
{
  NSMutableArray* views;
  NSArray<NSScreen*>* screens;

  _zoom = [self popup:@[]];
  for (int percent : ZOOMS)
    [_zoom addItemWithTitle:zoomTitle(percent)];
  [_zoom addItemWithTitle:toNSString(_("Fit to Window"))];
  _remoteResize =
    [self check:_("Resize remote session to match the window")];
  _displayMode = [self popup:@[
    toNSString(_("Windowed")),
    toNSString(_("Full screen on current monitor")),
    toNSString(_("Full screen on all monitors")),
    toNSString(_("Full screen on selected monitor(s)"))]];

  views = [NSMutableArray arrayWithArray:@[
    header(_("Zoom")), _zoom,
    header(_("Remote session")), _remoteResize,
    header(_("Display mode")), _displayMode]];

  _monitors = [NSMutableArray array];
  // Same order as the configuration uses
  screens = [NSScreen.screens
    sortedArrayUsingComparator:^(NSScreen* a, NSScreen* b) {
      if (NSMinX(a.frame) != NSMinX(b.frame))
        return NSMinX(a.frame) < NSMinX(b.frame) ? NSOrderedAscending
                                                 : NSOrderedDescending;
      return NSMaxY(a.frame) > NSMaxY(b.frame) ? NSOrderedAscending
                                               : NSOrderedDescending;
    }];
  for (NSScreen* screen in screens) {
    NSButton* check = [self check:""];
    check.title = [NSString stringWithFormat:@"%d: %@ (%d × %d)",
                   (int)_monitors.count + 1, screen.localizedName,
                   (int)NSWidth(screen.frame), (int)NSHeight(screen.frame)];
    check.tag = [NSScreen.screens indexOfObject:screen];
    [_monitors addObject:check];
    [views addObject:check];
  }

  [self addTab:_("Display") views:views];
}

- (void)createInput
{
  _viewOnly = [self check:_("View only (ignore mouse and keyboard)")];
  _emulateMB = [self check:_("Emulate middle mouse button")];
  _alwaysCursor =
    [self check:_("Show local cursor when not provided by server")];
  _cursorType = [self popup:@[toNSString(_("Dot")), toNSString(_("System"))]];
  _systemKeys =
    [self check:_("Always send all keyboard input in full screen")];
  _acceptClipboard = [self check:_("Accept clipboard from server")];
  _sendClipboard = [self check:_("Send clipboard to server")];

  [self addTab:_("Input") views:@[
    _viewOnly,
    header(_("Mouse")), _emulateMB, _alwaysCursor,
    labelled(_("Cursor type"), _cursorType),
    header(_("Keyboard")), _systemKeys,
    header(_("Clipboard")), _acceptClipboard, _sendClipboard]];
}

- (void)createShortcuts
{
  const char* titles[] = { _("⌃ Ctrl"), _("⇧ Shift"),
                           _("⌥ Option"), _("⌘ Cmd") };

  _modifiers = [NSMutableArray array];
  for (const char* title : titles)
    [_modifiers addObject:[self check:title]];

  _shortcutHelp = [NSTextField wrappingLabelWithString:@""];
  [_shortcutHelp.widthAnchor constraintEqualToConstant:520].active = YES;

  [self addTab:_("Keyboard shortcuts") views:@[
    [NSTextField labelWithString:
      toNSString(_("Modifier keys for keyboard shortcuts:"))],
    [NSStackView stackViewWithViews:_modifiers], _shortcutHelp]];
}

- (void)createCompression
{
  NSMutableArray* encodings = [NSMutableArray array];

  for (int encoding : ENCODINGS)
    [encodings addObject:toNSString(rfb::encodingName(encoding))];

  _autoSelect = [self check:_("Auto select")];
  _encoding = [self popup:encodings];
  _colour = [self popup:@[
    toNSString(_("Full")), toNSString(_("Medium")), toNSString(_("Low")),
    toNSString(_("Very low"))]];
  _customCompression = [self check:_("Custom compression level")];
  _compressLevel = [self levels];
  _jpeg = [self check:_("Allow JPEG compression")];
  _qualityLevel = [self levels];

  [self addTab:_("Compression") views:@[
    _autoSelect,
    labelled(_("Preferred encoding"), _encoding),
    labelled(_("Color level"), _colour),
    _customCompression,
    labelled(_("level (0=fast, 9=best)"), _compressLevel),
    _jpeg,
    labelled(_("quality (0=poor, 9=best)"), _qualityLevel)]];
}

- (void)createSecurity
{
  NSMutableArray* views;

  _encNone = [self check:_("None")];
  _authNone = [self check:_("None")];
  _authVnc = [self check:_("Standard VNC (insecure without encryption)")];
  _authPlain =
    [self check:_("Username and password (insecure without encryption)")];

  views = [NSMutableArray arrayWithArray:
    @[header(_("Encryption")), _encNone]];
#ifdef HAVE_GNUTLS
  _encTLS = [self check:_("TLS with anonymous certificates")];
  _encX509 = [self check:_("TLS with X509 certificates")];
  _ca = pathField();
  _crl = pathField();
  [views addObjectsFromArray:@[
    _encTLS, _encX509,
    labelled(_("Path to X509 CA certificate"), _ca),
    labelled(_("Path to X509 CRL file"), _crl)]];
#endif
#ifdef HAVE_NETTLE
  _encRSAAES = [self check:"RSA-AES"];
  _encRSAAES.action = @selector(rsaChanged:);
  [views addObject:_encRSAAES];
#endif
  [views addObjectsFromArray:
    @[header(_("Authentication")), _authNone, _authVnc, _authPlain]];

  [self addTab:_("Security") views:views];
}

- (void)createMisc
{
  _shared = [self check:_("Shared (don't disconnect other viewers)")];
  _reconnect = [self check:_("Ask to reconnect on connection errors")];

  _useKeychain =
    [self check:_("Offer to remember passwords in the Keychain")];
  _savedServers = [self popup:@[]];
  _forget = [NSButton buttonWithTitle:toNSString(_("Forget Password"))
                               target:self action:@selector(forget:)];
  _forgetAll = [NSButton
    buttonWithTitle:[toNSString(_("Remove All")) stringByAppendingString:@"..."]
             target:self action:@selector(forgetAll:)];

  [self addTab:_("Miscellaneous") views:@[
    _shared, _reconnect,
    header(_("Saved passwords")), _useKeychain,
    labelled(_("Server:"), _savedServers),
    [NSStackView stackViewWithViews:@[_forget, _forgetAll]]]];
}

- (void)loadSavedServers
{
  std::vector<std::string> servers = Keychain::servers();

  [_savedServers removeAllItems];
  for (const std::string& server : servers)
    [_savedServers addItemWithTitle:toNSString(server)];
  if (servers.empty())
    [_savedServers addItemWithTitle:toNSString(_("None"))];

  _savedServers.enabled = _forget.enabled = _forgetAll.enabled =
    !servers.empty();
}

// These don't wait for OK, as people expect them to be done right away
- (void)forget:(id)sender
{
  (void)sender;
  if (!Keychain::remove(_savedServers.titleOfSelectedItem.UTF8String))
    showError(_("The password could not be removed from the Keychain."));
  [self loadSavedServers];
}

- (void)forgetAll:(id)sender
{
  NSAlert* alert = [[NSAlert alloc] init];
  bool failed = false;

  (void)sender;

  alert.alertStyle = NSAlertStyleWarning;
  alert.messageText = toNSString(_("Remove all saved passwords?"));
  alert.informativeText =
    toNSString(_("This removes every password that TigerVNC has saved in "
                 "the Keychain. It cannot be undone."));
  [alert addButtonWithTitle:toNSString(_("Remove"))].
    hasDestructiveAction = YES;
  [alert addButtonWithTitle:toNSString(_("Cancel"))].keyEquivalent = @"\e";
  if ([alert runModal] != NSAlertFirstButtonReturn)
    return;

  for (const std::string& server : Keychain::servers()) {
    if (!Keychain::remove(server))
      failed = true;
  }
  if (failed)
    showError(_("The password could not be removed from the Keychain."));
  [self loadSavedServers];
}

/////////////////////////////// State //////////////////////////////////

static bool isOn(NSButton* button)
{
  return button.state == NSControlStateValueOn;
}

static void setOn(NSButton* button, bool on)
{
  button.state = on ? NSControlStateValueOn : NSControlStateValueOff;
}

- (unsigned)modifierMask
{
  unsigned mask = 0;
  for (NSUInteger i = 0; i < _modifiers.count; i++) {
    if (isOn(_modifiers[i]))
      mask |= MODIFIERS[i];
  }
  return mask;
}

- (void)rsaChanged:(id)sender
{
  // RSA-AES lets the server decide which of these to use
  if (isOn(_encRSAAES)) {
    setOn(_authVnc, true);
    setOn(_authPlain, true);
  }
  [self updateState:sender];
}

// Enables and disables things based on other settings
- (void)updateState:(id)sender
{
  bool automatic = isOn(_autoSelect);
  unsigned mask;

  (void)sender;

  _encoding.enabled = !automatic;
  _colour.enabled = !automatic;
  _qualityLevel.enabled = !automatic;
  _compressLevel.enabled = isOn(_customCompression);

  _ca.enabled = isOn(_encX509);
  _crl.enabled = isOn(_encX509);

  _cursorType.enabled = isOn(_alwaysCursor);

  for (NSButton* monitor in _monitors)
    monitor.enabled = _displayMode.indexOfSelectedItem == 3;

  mask = self.modifierMask;
  if (mask == 0) {
    _shortcutHelp.stringValue =
      toNSString(_("All keyboard shortcuts are disabled."));
  } else {
    std::string prefix, single, text;

    prefix = ShortcutHandler::modifierPrefix(mask);
    single = ShortcutHandler::modifierPrefix(mask, true);

    text = core::format(
      _("To release keyboard control from the session, press %s."),
      single.c_str());
    text += "\n\n";
    text += core::format(
      _("To pass all keyboard input to the session, press %sG."),
      prefix.c_str());
    text += "\n\n";
    text += core::format(
      _("To toggle full-screen mode, press %sEnter."), prefix.c_str());
    text += "\n\n";
    text += core::format(
      _("To open the session context menu, press %sM."), prefix.c_str());
    text += "\n\n";
    text += core::format(
      _("To send a key combination that includes %s directly to the "
        "session, press %sSpace, release the space bar without "
        "releasing %s, and press the desired key."),
      single.c_str(), prefix.c_str(), single.c_str());
    _shortcutHelp.stringValue = toNSString(text);
  }
}

- (void)loadOptions
{
  std::set<int> monitors;
  unsigned mask;

  /* Compression */
  setOn(_autoSelect, autoSelect);
  setOn(_jpeg, !rfb::CConnection::noJpeg);
  for (size_t i = 0; i < sizeof(ENCODINGS)/sizeof(*ENCODINGS); i++) {
    if (preferredEncoding == rfb::encodingName(ENCODINGS[i]))
      [_encoding selectItemAtIndex:i];
  }
  [_colour selectItemAtIndex:fullColour ? 0 : 3 - lowColourLevel];
  setOn(_customCompression, customCompressLevel);
  [_compressLevel selectItemAtIndex:compressLevel];
  [_qualityLevel selectItemAtIndex:qualityLevel];

  /* Security */
  rfb::Security security(rfb::SecurityClient::secTypes);

  for (NSButton* button : { _encNone, _encTLS, _encX509, _encRSAAES,
                            _authNone, _authVnc, _authPlain })
    setOn(button, false);

  for (uint8_t type : security.GetEnabledSecTypes()) {
    switch (type) {
    case rfb::secTypeNone:
      setOn(_encNone, true);
      setOn(_authNone, true);
      break;
    case rfb::secTypeVncAuth:
      setOn(_encNone, true);
      setOn(_authVnc, true);
      break;
    }
  }

  for (uint32_t type : security.GetEnabledExtSecTypes()) {
    switch (type) {
    case rfb::secTypePlain:
      setOn(_encNone, true);
      setOn(_authPlain, true);
      break;
    case rfb::secTypeTLSNone:
      setOn(_encTLS, true);
      setOn(_authNone, true);
      break;
    case rfb::secTypeTLSVnc:
      setOn(_encTLS, true);
      setOn(_authVnc, true);
      break;
    case rfb::secTypeTLSPlain:
      setOn(_encTLS, true);
      setOn(_authPlain, true);
      break;
    case rfb::secTypeX509None:
      setOn(_encX509, true);
      setOn(_authNone, true);
      break;
    case rfb::secTypeX509Vnc:
      setOn(_encX509, true);
      setOn(_authVnc, true);
      break;
    case rfb::secTypeX509Plain:
      setOn(_encX509, true);
      setOn(_authPlain, true);
      break;
    case rfb::secTypeRA2:
    case rfb::secTypeRA256:
      setOn(_encRSAAES, true);
      setOn(_authVnc, true);
      setOn(_authPlain, true);
      break;
    case rfb::secTypeRA2ne:
    case rfb::secTypeRAne256:
      setOn(_authVnc, true);
      /* fall through */
    case rfb::secTypeDH:
    case rfb::secTypeMSLogonII:
      setOn(_encNone, true);
      setOn(_authPlain, true);
      break;
    }
  }

#ifdef HAVE_GNUTLS
  _ca.stringValue = toNSString((const char*)rfb::CSecurityTLS::X509CA);
  _crl.stringValue = toNSString((const char*)rfb::CSecurityTLS::X509CRL);
#endif

  /* Input */
  setOn(_viewOnly, viewOnly);
  setOn(_emulateMB, emulateMiddleButton);
  setOn(_acceptClipboard, acceptClipboard);
  setOn(_sendClipboard, sendClipboard);
  setOn(_systemKeys, fullscreenSystemKeys);
  setOn(_alwaysCursor, alwaysCursor);
  [_cursorType selectItemAtIndex:cursorType == "system" ? 1 : 0];

  /* Keyboard shortcuts */
  mask = 0;
  for (core::EnumListEntry key : shortcutModifiers)
    mask |= ShortcutHandler::parseModifier(key.getValueStr().c_str());
  for (NSUInteger i = 0; i < _modifiers.count; i++)
    setOn(_modifiers[i], mask & MODIFIERS[i]);

  /* Display */
  for (NSUInteger i = 0; i < sizeof(ZOOMS)/sizeof(*ZOOMS); i++)
    _zoom.itemArray[i].representedObject = @(ZOOMS[i]);
  if (zoom.isFit()) {
    [_zoom selectItem:_zoom.lastItem];
  } else {
    NSInteger index =
      [_zoom indexOfItemWithRepresentedObject:@(zoom.percent())];
    if (index == -1) {
      // Something custom
      [_zoom addItemWithTitle:zoomTitle(zoom.percent())];
      _zoom.lastItem.representedObject = @(zoom.percent());
      index = _zoom.numberOfItems - 1;
    }
    [_zoom selectItemAtIndex:index];
  }
  setOn(_remoteResize, remoteResize);
  if (!fullScreen)
    [_displayMode selectItemAtIndex:0];
  else if (fullScreenMode == "all")
    [_displayMode selectItemAtIndex:2];
  else if (fullScreenMode == "selected")
    [_displayMode selectItemAtIndex:3];
  else
    [_displayMode selectItemAtIndex:1];

  monitors = fullScreenSelectedMonitors.getMonitors();
  for (NSButton* monitor in _monitors)
    setOn(monitor, monitors.count(monitor.tag) != 0);

  /* Misc. */
  setOn(_shared, shared);
  setOn(_reconnect, reconnectOnError);
  setOn(_useKeychain, useKeychain);
  [self loadSavedServers];

  [self updateState:nil];
}

- (void)storeOptions
{
  std::list<std::string> modifiers;
  std::set<int> monitors;

  /* Compression */
  autoSelect.setParam(isOn(_autoSelect));
  rfb::CConnection::noJpeg.setParam(!isOn(_jpeg));
  preferredEncoding.setParam(
    rfb::encodingName(ENCODINGS[_encoding.indexOfSelectedItem]));
  fullColour.setParam(_colour.indexOfSelectedItem == 0);
  if (_colour.indexOfSelectedItem != 0)
    lowColourLevel.setParam(3 - (int)_colour.indexOfSelectedItem);
  customCompressLevel.setParam(isOn(_customCompression));
  compressLevel.setParam((int)_compressLevel.indexOfSelectedItem);
  qualityLevel.setParam((int)_qualityLevel.indexOfSelectedItem);

  /* Security */
#if defined(HAVE_GNUTLS) || defined(HAVE_NETTLE)
  rfb::Security security;

  /* Process security types which don't use encryption */
  if (isOn(_encNone)) {
    if (isOn(_authNone))
      security.EnableSecType(rfb::secTypeNone);
    if (isOn(_authVnc)) {
      security.EnableSecType(rfb::secTypeVncAuth);
#ifdef HAVE_NETTLE
      security.EnableSecType(rfb::secTypeRA2ne);
      security.EnableSecType(rfb::secTypeRAne256);
#endif
    }
    if (isOn(_authPlain)) {
      security.EnableSecType(rfb::secTypePlain);
#ifdef HAVE_NETTLE
      security.EnableSecType(rfb::secTypeRA2ne);
      security.EnableSecType(rfb::secTypeRAne256);
      security.EnableSecType(rfb::secTypeDH);
      security.EnableSecType(rfb::secTypeMSLogonII);
#endif
    }
  }

#ifdef HAVE_GNUTLS
  /* Process security types which use TLS encryption */
  if (isOn(_encTLS)) {
    if (isOn(_authNone))
      security.EnableSecType(rfb::secTypeTLSNone);
    if (isOn(_authVnc))
      security.EnableSecType(rfb::secTypeTLSVnc);
    if (isOn(_authPlain))
      security.EnableSecType(rfb::secTypeTLSPlain);
  }

  /* Process security types which use X509 encryption */
  if (isOn(_encX509)) {
    if (isOn(_authNone))
      security.EnableSecType(rfb::secTypeX509None);
    if (isOn(_authVnc))
      security.EnableSecType(rfb::secTypeX509Vnc);
    if (isOn(_authPlain))
      security.EnableSecType(rfb::secTypeX509Plain);
  }

  rfb::CSecurityTLS::X509CA.setParam(_ca.stringValue.UTF8String);
  rfb::CSecurityTLS::X509CRL.setParam(_crl.stringValue.UTF8String);
#endif

#ifdef HAVE_NETTLE
  if (isOn(_encRSAAES)) {
    security.EnableSecType(rfb::secTypeRA2);
    security.EnableSecType(rfb::secTypeRA256);
  }
#endif

  rfb::SecurityClient::secTypes.setParam(security.ToString());
#endif

  /* Input */
  viewOnly.setParam(isOn(_viewOnly));
  emulateMiddleButton.setParam(isOn(_emulateMB));
  acceptClipboard.setParam(isOn(_acceptClipboard));
  sendClipboard.setParam(isOn(_sendClipboard));
  fullscreenSystemKeys.setParam(isOn(_systemKeys));
  alwaysCursor.setParam(isOn(_alwaysCursor));
  cursorType.setParam(_cursorType.indexOfSelectedItem == 1 ? "System"
                                                           : "Dot");

  /* Keyboard shortcuts */
  for (NSUInteger i = 0; i < _modifiers.count; i++) {
    if (isOn(_modifiers[i]))
      modifiers.push_back(ShortcutHandler::modifierString(MODIFIERS[i]));
  }
  shortcutModifiers.setParam(modifiers);

  /* Display */
  if (_zoom.selectedItem.representedObject == nil)
    zoom.setParam("Fit");
  else
    zoom.setPercent([_zoom.selectedItem.representedObject doubleValue]);
  remember_zoom();
  remoteResize.setParam(isOn(_remoteResize));
  fullScreen.setParam(_displayMode.indexOfSelectedItem != 0);
  switch (_displayMode.indexOfSelectedItem) {
  case 1:
    fullScreenMode.setParam("Current");
    break;
  case 2:
    fullScreenMode.setParam("All");
    break;
  case 3:
    fullScreenMode.setParam("Selected");
    break;
  }
  for (NSButton* monitor in _monitors) {
    if (isOn(monitor))
      monitors.insert((int)monitor.tag);
  }
  fullScreenSelectedMonitors.setMonitors(monitors);

  /* Misc. */
  shared.setParam(isOn(_shared));
  reconnectOnError.setParam(isOn(_reconnect));
  useKeychain.setParam(isOn(_useKeychain));

  options_changed();
}

- (void)ok:(id)sender
{
  (void)sender;
  // Make sure we have everything that has been typed
  [self.window makeFirstResponder:nil];
  [self.window orderOut:nil];
  [self storeOptions];
}

- (void)cancel:(id)sender
{
  (void)sender;
  [self.window orderOut:nil];
}

@end

void showSettingsWindow()
{
  // Always start fresh, as the monitors might have changed
  if ((controller == nil) || !controller.window.visible) {
    controller = [[SettingsWindowController alloc] init];
    [controller loadOptions];
  }
  [controller showWindow:nil];
  [NSApp activateIgnoringOtherApps:YES];
}
