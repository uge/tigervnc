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
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>

#include <vector>

#include <core/Exception.h>

#include <rfb/Exception.h>
#include <rfb/obfuscate.h>

#include "../i18n.h"
#include "../parameters.h"

#include "Prompts.h"
#include "util.h"

std::string UserPrompts::savedUsername;
std::string UserPrompts::savedPassword;

static NSModalResponse runAlert(NSAlert* alert)
{
  [NSApp activateIgnoringOtherApps:YES];
  return [alert runModal];
}

void showError(const char* text)
{
  NSAlert* alert = [[NSAlert alloc] init];
  alert.alertStyle = NSAlertStyleWarning;
  alert.messageText = @"TigerVNC";
  alert.informativeText = toNSString(text);
  [alert addButtonWithTitle:toNSString(_("OK"))];
  runAlert(alert);
}

bool askReconnect(const char* text)
{
  NSAlert* alert = [[NSAlert alloc] init];
  alert.alertStyle = NSAlertStyleWarning;
  alert.messageText = toNSString(_("Attempt to reconnect?"));
  alert.informativeText = toNSString(text);
  [alert addButtonWithTitle:toNSString(_("Yes"))];
  [alert addButtonWithTitle:toNSString(_("No"))].keyEquivalent = @"\e";
  return runAlert(alert) == NSAlertFirstButtonReturn;
}

void UserPrompts::resetPassword()
{
  savedUsername.clear();
  savedPassword.clear();
}

bool UserPrompts::getStoredPasswd(std::string* user, std::string* password)
{
  const char* passwordFileName(passwordFile);
  const char* envUsername = getenv("VNC_USERNAME");
  const char* envPassword = getenv("VNC_PASSWORD");

  assert(password);

  if (user && envUsername && envPassword) {
    *user = envUsername;
    *password = envPassword;
    return true;
  }

  if (!user && envPassword) {
    *password = envPassword;
    return true;
  }

  if (user && !savedUsername.empty() && !savedPassword.empty()) {
    *user = savedUsername;
    *password = savedPassword;
    return true;
  }

  if (!user && !savedPassword.empty()) {
    *password = savedPassword;
    return true;
  }

  if (!user && passwordFileName[0]) {
    std::vector<uint8_t> obfPwd(8);
    FILE* fp;

    fp = fopen(passwordFileName, "rb");
    if (!fp)
      throw core::posix_error(_("Opening password file failed"), errno);

    obfPwd.resize(fread(obfPwd.data(), 1, obfPwd.size(), fp));
    fclose(fp);

    *password = rfb::deobfuscate(obfPwd.data(), obfPwd.size());
    return true;
  }

  return false;
}

void UserPrompts::askUserPasswd(bool secure, const char* note,
                                std::string* user, std::string* password,
                                bool* remember)
{
  NSAlert* alert;
  NSStackView* stack;
  NSTextField *banner, *username;
  NSSecureTextField* passwd;
  NSButton *keep, *save;

  alert = [[NSAlert alloc] init];
  alert.messageText = toNSString(_("VNC authentication"));
  alert.informativeText = toNSString(note);
  [alert addButtonWithTitle:toNSString(_("OK"))];
  [alert addButtonWithTitle:toNSString(_("Cancel"))].keyEquivalent = @"\e";

  stack = [[NSStackView alloc] init];
  stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  stack.alignment = NSLayoutAttributeLeading;
  stack.spacing = 6;

  if (secure) {
    banner = [NSTextField labelWithString:
      [@"\U0001F512 " stringByAppendingString:
        toNSString(_("This connection is secure"))]];
    banner.textColor = NSColor.systemGreenColor;
  } else {
    banner = [NSTextField labelWithString:
      [@"\u26A0\uFE0E " stringByAppendingString:
        toNSString(_("This connection is not secure"))]];
    banner.textColor = NSColor.systemRedColor;
  }
  banner.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
  [stack addArrangedSubview:banner];

  username = nil;
  if (user) {
    username = [[NSTextField alloc] init];
    [username.widthAnchor constraintEqualToConstant:230].active = YES;
    [stack addArrangedSubview:
      [NSTextField labelWithString:toNSString(_("Username:"))]];
    [stack addArrangedSubview:username];
  }

  passwd = [[NSSecureTextField alloc] init];
  [passwd.widthAnchor constraintEqualToConstant:230].active = YES;
  [stack addArrangedSubview:
    [NSTextField labelWithString:toNSString(_("Password:"))]];
  [stack addArrangedSubview:passwd];

  keep = nil;
  if (reconnectOnError) {
    keep = [NSButton
      checkboxWithTitle:toNSString(_("Keep password for reconnect"))
                 target:nil action:nil];
    [stack addArrangedSubview:keep];
  }

  save = nil;
  if (remember) {
    save = [NSButton
      checkboxWithTitle:toNSString(_("Remember in Keychain"))
                 target:nil action:nil];
    [stack addArrangedSubview:save];
  }

  stack.frame = NSMakeRect(0, 0, 230, stack.fittingSize.height);
  alert.accessoryView = stack;
  [alert layout];
  alert.window.initialFirstResponder = user ? username : passwd;

  if (runAlert(alert) != NSAlertFirstButtonReturn)
    throw rfb::auth_cancelled();

  if (user)
    *user = username.stringValue.UTF8String;
  *password = passwd.stringValue.UTF8String;
  passwd.stringValue = @"";
  if (remember)
    *remember = save.state == NSControlStateValueOn;

  if (keep.state == NSControlStateValueOn) {
    if (user)
      savedUsername = *user;
    savedPassword = *password;
  }
}

bool UserPrompts::showMsgBox(rfb::MsgBoxFlags flags, const char* title,
                             const char* text)
{
  NSAlert* alert = [[NSAlert alloc] init];

  alert.messageText = toNSString(title);
  alert.informativeText = toNSString(text);
  if (((flags & 0xf0) == rfb::M_ICONERROR) ||
      ((flags & 0xf0) == rfb::M_ICONWARNING))
    alert.alertStyle = NSAlertStyleCritical;

  switch (flags & 0xf) {
  case rfb::M_OKCANCEL:
    [alert addButtonWithTitle:toNSString(_("OK"))];
    [alert addButtonWithTitle:toNSString(_("Cancel"))].keyEquivalent = @"\e";
    break;
  case rfb::M_YESNO:
    [alert addButtonWithTitle:toNSString(_("Yes"))];
    [alert addButtonWithTitle:toNSString(_("No"))].keyEquivalent = @"\e";
    break;
  case rfb::M_OK:
  default:
    [alert addButtonWithTitle:toNSString(_("OK"))];
    runAlert(alert);
    return true;
  }

  return runAlert(alert) == NSAlertFirstButtonReturn;
}
