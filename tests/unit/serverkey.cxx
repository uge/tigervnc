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

#include <string>

#include <gtest/gtest.h>

#include "macos/ServerKey.h"

TEST(ServerKey, sameServer)
{
  for (const char* name : { "fast", "FAST", "fast:0", "fast::5900",
                            "  fast  ", "fast.", "Fast:5900" })
    EXPECT_EQ(serverKey(name), std::string("fast:5900"));
  for (const char* name : { "host:10", "host::5910", "HOST:5910" })
    EXPECT_EQ(serverKey(name), std::string("host:5910"));
}

TEST(ServerKey, differentServers)
{
  // Several servers on the same machine
  EXPECT_EQ(serverKey("host:1"), std::string("host:5901"));
  EXPECT_EQ(serverKey("host:2"), std::string("host:5902"));
  // Low port numbers rather than displays
  EXPECT_EQ(serverKey("host::1"), std::string("host:1"));
  EXPECT_EQ(serverKey("host.example.com"),
            std::string("host.example.com:5900"));
  EXPECT_EQ(serverKey("10.0.0.1:1"), std::string("10.0.0.1:5901"));
}

TEST(ServerKey, noHost)
{
  EXPECT_EQ(serverKey(""), std::string("localhost:5900"));
  EXPECT_EQ(serverKey(":1"), std::string("localhost:5901"));
}

TEST(ServerKey, ipv6)
{
  for (const char* name : { "[fe80::1]:1", "[FE80::1]::5901",
                            "[fe80:0:0:0:0:0:0:1]:1" })
    EXPECT_EQ(serverKey(name), std::string("[fe80::1]:5901"));
  EXPECT_EQ(serverKey("fe80::1:2"), std::string("[fe80::1:2]:5900"));
  // This is really a host name and a port
  EXPECT_EQ(serverKey("fe80::1"), std::string("fe80:1"));
}

TEST(ServerKey, notAServer)
{
  for (const char* name : { "/tmp/vnc.sock", "dir/vnc", "host:abc",
                            "[fe80::1", "host::0", "host::65536",
                            "host::-5" })
    EXPECT_EQ(serverKey(name), std::string(""));
}

TEST(ServerKey, useOfSavedLogin)
{
  for (bool user : { false, true }) {
    EXPECT_EQ(checkSavedLogin(user, false, user, false), UseSavedLogin);
    EXPECT_EQ(checkSavedLogin(user, false, user, true), UseSavedLogin);
    EXPECT_EQ(checkSavedLogin(user, true, user, true), UseSavedLogin);
    // Never on something worse than it was saved for
    EXPECT_EQ(checkSavedLogin(user, true, user, false), LessSecure);
    EXPECT_EQ(checkSavedLogin(user, true, !user, false), LessSecure);
    EXPECT_EQ(checkSavedLogin(user, false, !user, false), DifferentLogin);
    EXPECT_EQ(checkSavedLogin(user, true, !user, true), DifferentLogin);
  }
}
