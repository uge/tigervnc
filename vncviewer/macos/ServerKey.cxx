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

#include <arpa/inet.h>
#include <ctype.h>
#include <string.h>

#include <exception>

#include <core/string.h>
#include <network/TcpSocket.h>

#include "ServerKey.h"

std::string serverKey(const char* vncServerName)
{
  std::string host;
  int port;
  struct in6_addr addr;
  char buffer[INET6_ADDRSTRLEN];

  // Unix sockets are just a file, that anyone could have created
  if (strchr(vncServerName, '/') != nullptr)
    return "";

  try {
    network::getHostAndPort(vncServerName, &host, &port);
  } catch (std::exception&) {
    return "";
  }

  if ((port < 1) || (port > 65535))
    return "";

  for (char& c : host)
    c = tolower((unsigned char)c);

  // The same IPv6 address can be written in many ways
  if (inet_pton(AF_INET6, host.c_str(), &addr) == 1)
    host = inet_ntop(AF_INET6, &addr, buffer, sizeof(buffer));

  // A fully qualified name can end with a dot
  if ((host.size() > 1) && (host.back() == '.'))
    host.pop_back();

  if (host.find(':') != std::string::npos)
    host = "[" + host + "]";

  return core::format("%s:%d", host.c_str(), port);
}

SavedLoginUse checkSavedLogin(bool savedUser, bool savedSecure,
                              bool wantUser, bool secure)
{
  if (savedSecure && !secure)
    return LessSecure;
  if (savedUser != wantUser)
    return DifferentLogin;
  return UseSavedLogin;
}
