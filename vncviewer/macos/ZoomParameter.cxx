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

#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#include <core/LogWriter.h>
#include <core/string.h>

#include "../i18n.h"

#include "ZoomParameter.h"

static core::LogWriter vlog("ZoomParameter");

ZoomParameter::ZoomParameter(const char* name_, const char* desc_,
                             const char* v)
  : StringParameter(name_, desc_, v)
{
}

bool ZoomParameter::setParam(const char* v)
{
  double percent;
  char* end;

  if (strcasecmp(v, "Fit") == 0)
    return StringParameter::setParam("Fit");

  // These are from when there were just two choices
  if (strcasecmp(v, "Native") == 0)
    return setPercent(100);
  if (strcasecmp(v, "2x") == 0)
    return setPercent(200);

  percent = strtod(v, &end);
  while (*end == ' ')
    end++;
  if (*end == '%')
    end++;
  if ((end == v) || (*end != '\0') || !setPercent(percent)) {
    vlog.error(_("Invalid zoom \"%s\", should be Fit or %d to %d percent"),
               v, MIN, MAX);
    return false;
  }

  return true;
}

bool ZoomParameter::setPercent(double percent)
{
  // This also gets rid of NaN
  if (!((percent >= MIN) && (percent <= MAX)))
    return false;

  // Two decimals is more than enough for even the largest screens
  return StringParameter::setParam(
    core::format("%g", round(percent * 100) / 100).c_str());
}

bool ZoomParameter::isFit() const
{
  return strcmp(*this, "Fit") == 0;
}

double ZoomParameter::percent() const
{
  return isFit() ? 100 : atof(*this);
}
