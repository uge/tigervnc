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
#import <Security/Security.h>

#include <string.h>

#include <algorithm>

#include <core/LogWriter.h>

#include "Keychain.h"
#include "util.h"

static core::LogWriter vlog("Keychain");

static NSString* const SECURE_KEY = @"secure";
static NSString* const USER_KEY = @"user";

void wipe(std::string* str)
{
  if (!str->empty())
    memset_s(&(*str)[0], str->size(), 0, str->size());
  str->clear();
}

SavedLogin::~SavedLogin()
{
  wipe(&password);
}

// Only gives the result code, as anything else could be sensitive
static void logError(const char* what, OSStatus status)
{
  NSString* message =
    CFBridgingRelease(SecCopyErrorMessageString(status, nullptr));
  vlog.error("Failed to %s: %s (%d)", what,
             message ? message.UTF8String : "Unknown error", (int)status);
}

// This is what separates our items from those of others
static NSString* serviceName()
{
  NSString* identifier = NSBundle.mainBundle.bundleIdentifier;
  return identifier ? identifier : @"com.tigervnc.vncviewer.native";
}

// We use the login keychain, as the newer kind requires the application to
// be signed by a registered developer. Items there never leave this Mac, are
// only available when it is unlocked, and other applications need permission
// from the user to read them.
static NSMutableDictionary* baseQuery()
{
  return [NSMutableDictionary dictionaryWithDictionary:@{
    (id)kSecClass: (id)kSecClassGenericPassword,
    (id)kSecAttrService: serviceName(),
    (id)kSecAttrSynchronizable: @NO,
  }];
}

static NSMutableDictionary* serverQuery(const std::string& server)
{
  NSMutableDictionary* query = baseQuery();
  query[(id)kSecAttrAccount] = toNSString(server);
  return query;
}

bool Keychain::find(const std::string& server, SavedLogin* login)
{
  NSMutableDictionary* query = serverQuery(server);
  CFTypeRef result = nullptr;
  OSStatus status;
  NSDictionary* attributes;
  NSData* data;
  NSDictionary* details;

  query[(id)kSecReturnAttributes] = @YES;
  query[(id)kSecMatchLimit] = (id)kSecMatchLimitOne;

  status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
  if (status != errSecSuccess) {
    if (status != errSecItemNotFound)
      logError("look for a saved password", status);
    return false;
  }

  attributes = CFBridgingRelease(result);
  data = attributes[(id)kSecAttrGeneric];
  details = nil;
  if ([data isKindOfClass:[NSData class]])
    details = [NSJSONSerialization JSONObjectWithData:data options:0
                                                error:nil];
  if (![details isKindOfClass:[NSDictionary class]])
    details = @{};

  // Be careful with anything we don't fully understand
  login->secure = true;
  if ([details[SECURE_KEY] isKindOfClass:[NSNumber class]])
    login->secure = [details[SECURE_KEY] boolValue];
  login->hasUser = [details[USER_KEY] isKindOfClass:[NSString class]];
  login->user = login->hasUser ? [details[USER_KEY] UTF8String] : "";

  return true;
}

bool Keychain::read(const std::string& server, SavedLogin* login)
{
  NSMutableDictionary* query = serverQuery(server);
  __block CFTypeRef result = nullptr;
  __block OSStatus status = errSecSuccess;
  __block bool done = false;
  NSData* data;

  query[(id)kSecReturnData] = @YES;
  query[(id)kSecMatchLimit] = (id)kSecMatchLimitOne;

  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    CFTypeRef found = nullptr;
    OSStatus code;
    code = SecItemCopyMatching((__bridge CFDictionaryRef)query, &found);
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
      result = found;
      status = code;
      done = true;
    });
    CFRunLoopWakeUp(CFRunLoopGetMain());
  });
  // This can take a long time if the user is asked something
  while (!done) {
    @autoreleasepool {
      NSEvent* event =
        [NSApp nextEventMatchingMask:NSEventMaskAny
                           untilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]
                              inMode:NSDefaultRunLoopMode dequeue:YES];
      if (event != nil)
        [NSApp sendEvent:event];
    }
  }

  if (status != errSecSuccess) {
    logError("read the saved password", status);
    return false;
  }

  data = CFBridgingRelease(result);
  wipe(&login->password);
  login->password.assign((const char*)data.bytes, data.length);

  return true;
}

void Keychain::save(const std::string& server, const SavedLogin& login)
{
  static dispatch_queue_t queue =
    dispatch_queue_create("com.tigervnc.vncviewer.keychain", nullptr);

  NSMutableDictionary* query = serverQuery(server);
  NSMutableDictionary* item = serverQuery(server);
  NSMutableDictionary* details = [NSMutableDictionary dictionary];
  NSMutableData* data = [NSMutableData dataWithBytes:login.password.data()
                                              length:login.password.size()];

  details[SECURE_KEY] = @(login.secure);
  if (login.hasUser)
    details[USER_KEY] = toNSString(login.user);

  item[(id)kSecValueData] = data;
  item[(id)kSecAttrGeneric] =
    [NSJSONSerialization dataWithJSONObject:details options:0 error:nil];
  item[(id)kSecAttrLabel] =
    [NSString stringWithFormat:@"TigerVNC (%@)", toNSString(server)];
  item[(id)kSecAttrDescription] = @"VNC password";

  dispatch_async(queue, ^{
    OSStatus status;

    // Changing an existing item would keep any old access rights, which
    // might be for a previous version of us
    status = SecItemDelete((__bridge CFDictionaryRef)query);
    if ((status != errSecSuccess) && (status != errSecItemNotFound))
      logError("replace the saved password", status);
    status = SecItemAdd((__bridge CFDictionaryRef)item, nullptr);
    if (status != errSecSuccess)
      logError("save the password", status);
    else
      vlog.info("Saved the password in the Keychain");

    [data resetBytesInRange:NSMakeRange(0, data.length)];
  });
}

bool Keychain::remove(const std::string& server)
{
  OSStatus status =
    SecItemDelete((__bridge CFDictionaryRef)serverQuery(server));
  if ((status != errSecSuccess) && (status != errSecItemNotFound)) {
    logError("remove the saved password", status);
    return false;
  }
  return true;
}

std::vector<std::string> Keychain::servers()
{
  std::vector<std::string> names;
  NSMutableDictionary* query = baseQuery();
  CFTypeRef result = nullptr;
  OSStatus status;

  query[(id)kSecReturnAttributes] = @YES;
  query[(id)kSecMatchLimit] = (id)kSecMatchLimitAll;

  status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
  if (status != errSecSuccess) {
    if (status != errSecItemNotFound)
      logError("list saved passwords", status);
    return names;
  }

  for (NSDictionary* item in (NSArray*)CFBridgingRelease(result)) {
    NSString* account = item[(id)kSecAttrAccount];
    if ([account isKindOfClass:[NSString class]])
      names.push_back(account.UTF8String);
  }
  std::sort(names.begin(), names.end());

  return names;
}
