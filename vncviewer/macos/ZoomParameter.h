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

#ifndef __ZOOMPARAMETER_H__
#define __ZOOMPARAMETER_H__

#include <core/Configuration.h>

// Either "Fit", or the number of physical pixels used for each remote
// pixel, as a percentage

class ZoomParameter : public core::StringParameter {
public:
  ZoomParameter(const char* name_, const char* desc_, const char* v);

  using core::StringParameter::setParam;
  bool setParam(const char* value) override;
  bool setPercent(double percent);

  bool isFit() const;
  // Only valid when not isFit()
  double percent() const;

  static const int MIN = 50;
  static const int MAX = 400;
};

#endif
