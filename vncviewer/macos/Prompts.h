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

#ifndef __PROMPTS_H__
#define __PROMPTS_H__

#include <string>

#include <rfb/CConnection.h>

// All of these wait for the user

void showError(const char* text);
bool askReconnect(const char* text);

class UserPrompts {
public:
  // Throws auth_cancelled if the user doesn't want to
  static void getUserPasswd(bool secure, std::string* user,
                            std::string* password);
  static bool showMsgBox(rfb::MsgBoxFlags flags, const char* title,
                         const char* text);

  static void resetPassword();

private:
  // Only ever kept in memory, for reconnects
  static std::string savedUsername;
  static std::string savedPassword;
};

#endif
