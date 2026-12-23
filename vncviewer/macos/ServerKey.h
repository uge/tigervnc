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

#ifndef __SERVERKEY_H__
#define __SERVERKEY_H__

#include <string>

// Gives the same result for everything that means the same server, e.g.
// "Host:1" and "host::5901". Nothing is looked up, so different names for
// the same machine are still different servers.
//
// The result is empty if there isn't a well defined server.
std::string serverKey(const char* vncServerName);

enum SavedLoginUse {
  UseSavedLogin,
  // The server now wants a user name as well, or no longer wants one
  DifferentLogin,
  // The connection isn't as well protected as when it was saved
  LessSecure,
};

SavedLoginUse checkSavedLogin(bool savedUser, bool savedSecure,
                              bool wantUser, bool secure);

#endif
