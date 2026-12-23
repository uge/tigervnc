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

// Native version of the parts of MonitorIndicesParameter that need to know
// about the monitors of the system

#ifdef HAVE_CONFIG_H
#include <config.h>
#endif

#import <Cocoa/Cocoa.h>

#include <algorithm>

#include <core/LogWriter.h>

#include "../MonitorIndicesParameter.h"
#include "../i18n.h"

static core::LogWriter vlog("MonitorIndicesParameter");

MonitorIndicesParameter::MonitorIndicesParameter(const char* name_,
                                                 const char* desc_,
                                                 const ListType& v)
  : IntListParameter(name_, desc_, v, 1, INT_MAX)
{
}

// Returns indices for [NSScreen screens]
std::set<int> MonitorIndicesParameter::getMonitors() const
{
  std::set<int> indices;
  std::vector<Monitor> monitors = fetchMonitors();

  if (monitors.empty()) {
    vlog.error(_("Failed to get system monitor configuration"));
    return indices;
  }

  // Go through the monitors and see what indices are present in the config.
  for (size_t i = 0; i < monitors.size(); i++) {
    if (std::find(begin(), end(), (int)i+1) != end())
      indices.insert(monitors[i].fltkIndex);
  }

  return indices;
}

bool MonitorIndicesParameter::setParam(const char* v)
{
  if (!IntListParameter::setParam(v))
    return false;

  for (int index : value) {
    if ((index <= 0) || (index > (int)NSScreen.screens.count))
      vlog.error(_("Monitor index %d does not exist"), index);
  }

  return true;
}

void MonitorIndicesParameter::setMonitors(const std::set<int>& indices)
{
  std::list<int> configIndices;
  std::vector<Monitor> monitors = fetchMonitors();

  if (monitors.empty()) {
    vlog.error(_("Failed to get system monitor configuration"));
    // Don't return, store the configuration anyways.
  }

  for (size_t i = 0; i < monitors.size(); i++) {
    if (indices.count(monitors[i].fltkIndex) != 0)
      configIndices.push_back(i+1);
  }

  IntListParameter::setParam(configIndices);
}

std::vector<MonitorIndicesParameter::Monitor>
MonitorIndicesParameter::fetchMonitors()
{
  std::vector<Monitor> monitors;
  int index;

  // Mirrored screens are only included once
  index = 0;
  for (NSScreen* screen in NSScreen.screens) {
    Monitor monitor;
    NSRect frame = screen.frame;

    // The configuration is based on coordinates from the top left
    monitor.x = NSMinX(frame);
    monitor.y = NSMaxY(NSScreen.screens[0].frame) - NSMaxY(frame);
    monitor.w = NSWidth(frame);
    monitor.h = NSHeight(frame);
    monitor.fltkIndex = index++;
    monitors.push_back(monitor);
  }

  // Sort the monitors according to the specification in the vncviewer manual.
  std::sort(monitors.begin(), monitors.end(),
            [](const Monitor& a, const Monitor& b) {
              return (a.x != b.x) ? (a.x < b.x) : (a.y < b.y);
            });

  return monitors;
}
