// SPDX-License-Identifier: MPL-2.0
#ifndef RUNNER_AUDIO_FORMATS_H_
#define RUNNER_AUDIO_FORMATS_H_

#include <string>

// PLAY-DSK-004: the compressed formats that the default audio device takes
// untouched (HDMI or S/PDIF to a receiver), as mpv's `audio-spdif` lists
// them: "ac3,dts"; empty for headphones, speakers and no device at all.
std::string PassthroughFormats();

#endif  // RUNNER_AUDIO_FORMATS_H_
