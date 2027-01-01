// SPDX-License-Identifier: MPL-2.0
//! The loopback server behind `api::dsd` (MUS-010).

use std::sync::{Arc, Mutex, OnceLock, PoisonError};

use pa_dsd::{DsdError, DsdFile, DsdWav, Form};
use pa_proxy::{Opener, Proxy, ProxyOptions};
use pa_vfs::{ByteSource, ErrorKind, VfsError};

use crate::api::dsd::DsdStream;

const NAME: &str = "track.wav";

pub(crate) fn url(uri: String, dop_rates: Vec<u32>) -> Option<String> {
    let proxy = proxy()?;
    let id = streams().add(uri, dop_rates);
    Some(proxy.url(&format!("{id}/{NAME}")))
}

pub(crate) fn info(url: &str) -> Option<DsdStream> {
    let path = url.strip_prefix(&proxy()?.base_url())?;
    streams().with(path, |s| s.info)?
}

struct Stream {
    uri: String,
    dop_rates: Vec<u32>,
    info: Option<DsdStream>,
}

/// Every address handed out. The true ones, which may carry a token, stay
/// here: libmpv logs what it opens.
#[derive(Default)]
struct Streams(Mutex<Vec<Stream>>);

fn streams() -> &'static Arc<Streams> {
    static STREAMS: OnceLock<Arc<Streams>> = OnceLock::new();
    STREAMS.get_or_init(Arc::default)
}

fn proxy() -> Option<&'static Proxy> {
    static PROXY: OnceLock<Option<Proxy>> = OnceLock::new();
    PROXY
        .get_or_init(|| Proxy::start(streams().clone(), ProxyOptions::default()).ok())
        .as_ref()
}

impl Streams {
    fn add(&self, uri: String, dop_rates: Vec<u32>) -> usize {
        let mut all = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        let known = all
            .iter()
            .position(|s| s.uri == uri && s.dop_rates == dop_rates);
        known.unwrap_or_else(|| {
            all.push(Stream {
                uri,
                dop_rates,
                info: None,
            });
            all.len() - 1
        })
    }

    /// The stream at `<id>/track.wav`.
    fn with<T>(&self, path: &str, use_it: impl FnOnce(&mut Stream) -> T) -> Option<T> {
        let id = path.trim_start_matches('/').strip_suffix(NAME)?;
        let id: usize = id.strip_suffix('/')?.parse().ok()?;
        let mut all = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        all.get_mut(id).map(use_it)
    }
}

impl Opener for Streams {
    fn open(&self, resource: &str) -> pa_vfs::Result<Arc<dyn ByteSource>> {
        let (uri, rates) = self
            .with(resource, |s| (s.uri.clone(), s.dop_rates.clone()))
            .ok_or_else(|| VfsError::new(ErrorKind::NotFound, "no such stream"))?;
        let source = crate::uri_source::open(&uri)?;
        let made = DsdFile::open(Arc::clone(&source)).and_then(|file| {
            let h = file.header();
            let dop = h.channels <= 2
                && DsdWav::dop_rate(h.rate).is_some_and(|rate| rates.contains(&rate));
            let info = (h.rate, dop);
            Ok((
                DsdWav::new(file, if dop { Form::Dop } else { Form::Pcm })?,
                info,
            ))
        });
        match made {
            Ok((wav, (dsd_rate_hz, dop))) => {
                let info = DsdStream {
                    dsd_rate_hz,
                    pcm_rate_hz: wav.rate(),
                    dop,
                };
                self.with(resource, |s| s.info = Some(info));
                Ok(Arc::new(wav))
            }
            Err(DsdError::Source(e)) => Err(e),
            Err(_) => Ok(source),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 64 bytes of silence in each of two channels.
    fn dff(rate: u32, sound: &[u8; 4]) -> Vec<u8> {
        let mut out = b"FRM8\0\0\0\0\0\0\0\xC6DSD PROP\0\0\0\0\0\0\0\x2A".to_vec();
        out.extend(b"SND FS  \0\0\0\0\0\0\0\x04");
        out.extend(rate.to_be_bytes());
        out.extend(b"CHNL\0\0\0\0\0\0\0\x0A\0\x02SLFTSRGT");
        out.extend(sound);
        out.extend(b"\0\0\0\0\0\0\0\x80");
        out.extend([0x69; 128]);
        out
    }

    fn open(url: &str) -> Arc<dyn ByteSource> {
        pa_proxy::open_local(url).expect("our address").unwrap()
    }

    #[test]
    fn a_file_goes_out_as_the_device_takes_it() {
        let dir = tempfile::tempdir().unwrap();
        let put = |name: &str, rate, sound| {
            let path = dir.path().join(name);
            std::fs::write(&path, dff(rate, sound)).unwrap();
            path.to_str().unwrap().to_owned()
        };
        let dsd64 = put("a.dff", 2_822_400, b"DSD ");
        let dsd128 = put("b.dff", 5_644_800, b"DSD ");
        let packed = put("c.dff", 2_822_400, b"DST ");

        let address = url(dsd64.clone(), vec![176_400]).unwrap();
        assert!(address.ends_with("/track.wav") && !address.contains("a.dff"));
        assert_eq!(info(&address), None);
        let mut head = [0; 50];
        open(&address).read_exact_at(0, &mut head).unwrap();
        assert_eq!(&head[..4], b"RIFF");
        assert_eq!(head[44..], [0x69, 0x69, 5, 0x69, 0x69, 5]);
        let as_file = |dsd_rate_hz, pcm_rate_hz, dop| {
            Some(DsdStream {
                dsd_rate_hz,
                pcm_rate_hz,
                dop,
            })
        };
        assert_eq!(info(&address), as_file(2_822_400, 176_400, true));
        // The same question, the same address.
        assert_eq!(url(dsd64, vec![176_400]), Some(address));

        // The device stops at 176.4 kHz: DSD128 becomes PCM.
        let address = url(dsd128, vec![176_400]).unwrap();
        open(&address);
        assert_eq!(info(&address), as_file(5_644_800, 176_400, false));

        // For FFmpeg, as it is.
        let address = url(packed, vec![176_400]).unwrap();
        open(&address).read_exact_at(0, &mut head).unwrap();
        assert_eq!(&head[..4], b"FRM8");
        assert_eq!(info(&address), None);
    }

    #[test]
    fn what_is_not_there() {
        let address = url("/kinolune-no-such-dir/a.dsf".into(), vec![]).unwrap();
        assert!(pa_proxy::open_local(&address).unwrap().is_err());
        let other = address.replace("/track.wav", "9999/track.wav");
        assert!(pa_proxy::open_local(&other).unwrap().is_err());
        assert_eq!(info("http://127.0.0.1:1/0/track.wav"), None);
    }
}
