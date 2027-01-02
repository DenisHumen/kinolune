// SPDX-License-Identifier: MPL-2.0
#include "glass.h"

namespace Kinolune
{
KWIN_EFFECT_FACTORY_SUPPORTED_ENABLED(GlassEffect, "metadata.json", return GlassEffect::supported();, return GlassEffect::enabledByDefault();)
}

#include "main.moc"
