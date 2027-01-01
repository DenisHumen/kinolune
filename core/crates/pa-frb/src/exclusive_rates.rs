// SPDX-License-Identifier: MPL-2.0
//! Which rates the default output of Windows takes for one program alone
//! (MUS-010). Asks only: nothing is opened and nothing sounds.

use crate::api::dsd::ExclusiveRates;

/// The device, and those of `wanted` it takes in stereo with at least 24
/// bits; empty where this is not Windows, or there is no device.
#[cfg(not(windows))]
pub(crate) fn exclusive_rates(_wanted: &[u32]) -> ExclusiveRates {
    ExclusiveRates::default()
}

/// The device, and those of `wanted` it takes in stereo with at least 24
/// bits; empty where this is not Windows, or there is no device.
#[cfg(windows)]
pub(crate) fn exclusive_rates(wanted: &[u32]) -> ExclusiveRates {
    let wanted = wanted.to_vec();
    // COM is set up per thread, and the caller's may have it otherwise.
    std::thread::spawn(move || ask(&wanted).unwrap_or_default())
        .join()
        .unwrap_or_default()
}

#[cfg(windows)]
fn ask(wanted: &[u32]) -> windows::core::Result<ExclusiveRates> {
    use windows::Win32::Media::Audio::{
        AUDCLNT_SHAREMODE_EXCLUSIVE, IAudioClient, IMMDeviceEnumerator, MMDeviceEnumerator,
        eMultimedia, eRender,
    };
    use windows::Win32::System::Com::{
        CLSCTX_ALL, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx, CoTaskMemFree,
        CoUninitialize,
    };

    struct Com;
    impl Drop for Com {
        fn drop(&mut self) {
            // SAFETY: made only after CoInitializeEx on this thread, and
            // dropped after every interface below.
            unsafe { CoUninitialize() };
        }
    }

    // SAFETY: plain COM calls on this thread, which has just set COM up; the
    // format lives through the call it is passed to.
    unsafe {
        CoInitializeEx(None, COINIT_MULTITHREADED).ok()?;
        let _com = Com;
        let devices: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
        // The one libmpv plays to.
        let device = devices.GetDefaultAudioEndpoint(eRender, eMultimedia)?;
        let id = device.GetId()?;
        let name = id.to_string().unwrap_or_default();
        CoTaskMemFree(Some(id.as_ptr().cast()));
        let client: IAudioClient = device.Activate(CLSCTX_ALL, None)?;
        let takes = |rate: u32| {
            [(32, 24), (24, 24), (32, 32)]
                .into_iter()
                .any(|(bits, used)| {
                    let format = wave_format(rate, bits, used);
                    let format = std::ptr::from_ref(&format).cast();
                    client
                        .IsFormatSupported(AUDCLNT_SHAREMODE_EXCLUSIVE, format, None)
                        .is_ok()
                })
        };
        Ok(ExclusiveRates {
            // libmpv knows it without the part all outputs share.
            device: name.trim_start_matches("{0.0.0.00000000}.").to_owned(),
            rates: wanted.iter().copied().filter(|r| takes(*r)).collect(),
        })
    }
}

/// Stereo PCM: `bits` per sample, of which `used` count.
#[cfg(windows)]
fn wave_format(
    rate: u32,
    bits: u16,
    used: u16,
) -> windows::Win32::Media::Audio::WAVEFORMATEXTENSIBLE {
    use windows::Win32::Media::Audio::{
        WAVEFORMATEX, WAVEFORMATEXTENSIBLE, WAVEFORMATEXTENSIBLE_0,
    };
    use windows::Win32::Media::KernelStreaming::{
        KSDATAFORMAT_SUBTYPE_PCM, WAVE_FORMAT_EXTENSIBLE,
    };

    let frame = bits / 8 * 2;
    WAVEFORMATEXTENSIBLE {
        Format: WAVEFORMATEX {
            wFormatTag: WAVE_FORMAT_EXTENSIBLE as u16,
            nChannels: 2,
            nSamplesPerSec: rate,
            nAvgBytesPerSec: rate * u32::from(frame),
            nBlockAlign: frame,
            wBitsPerSample: bits,
            cbSize: 22,
        },
        Samples: WAVEFORMATEXTENSIBLE_0 {
            wValidBitsPerSample: used,
        },
        dwChannelMask: 3,
        SubFormat: KSDATAFORMAT_SUBTYPE_PCM,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// With a device or without one: an answer, and only about what was
    /// asked.
    #[test]
    fn an_answer_to_the_question() {
        let wanted = [44_100, 176_400, 7];
        let ExclusiveRates { device, rates } = exclusive_rates(&wanted);
        let taken = rates;
        assert!(taken.is_empty() || !device.is_empty());
        assert!(!device.contains("}."), "{device}");
        assert!(taken.iter().all(|r| wanted.contains(r)));
        assert!(!taken.contains(&7));
        assert!(exclusive_rates(&[]).rates.is_empty());
    }
}
