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

#ifndef __KEYCHAIN_H__
#define __KEYCHAIN_H__

#include <string>
#include <vector>

// Logins that the user has asked us to remember. They are kept in the login
// keychain, and nothing here ever touches the items of anyone else.
//
// Servers are identified by what serverKey() returns.

struct SavedLogin {
  SavedLogin() : hasUser(false), secure(false) {}
  ~SavedLogin();

  bool hasUser;
  std::string user;
  std::string password;
  // Was the connection secure when this was saved?
  bool secure;
};

// Overwrites the contents before getting rid of it
void wipe(std::string* str);

namespace Keychain {

  // Gets everything but the password, which never involves the user
  bool find(const std::string& server, SavedLogin* login);

  // Also gets the password. The user might be asked for permission, or to
  // unlock the keychain, so this waits whilst still handling events.
  bool read(const std::string& server, SavedLogin* login);

  // Replaces any existing login. This is done in the background.
  void save(const std::string& server, const SavedLogin& login);

  bool remove(const std::string& server);

  std::vector<std::string> servers();

}

#endif
