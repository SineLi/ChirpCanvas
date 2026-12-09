#pragma once

#include "chirp/sun_times.hpp"

#include <string>

namespace chirp {
std::string panel_date_text(const CivilTime& civil, bool include_lunar = true);
}  // namespace chirp
