// SPDX-License-Identifier: MPL-2.0
//! Colours, type and what the desktop says about them. The colours are those of the web control
//! and of docs/design/os-v3 ("Onyx"), dark and light.

use std::path::PathBuf;
use std::process::Command;
use std::sync::Arc;

use egui::epaint::text::VariationCoords;
use egui::{Color32, FontData, FontDefinitions, FontFamily, FontId};

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Palette {
    pub base: Color32,
    pub raised: Color32,
    pub ink: Color32,
    /// Second and third voice; both are readable on `base` and `raised`.
    pub ink_2: Color32,
    pub ink_on: Color32,
    pub edge: Color32,
    /// Edge of a control: 3 to 1 on every surface.
    pub control: Color32,
    pub hover: Color32,
    pub selected: Color32,
    /// The main button: the inversion of the page.
    pub fill: Color32,
    pub on_fill: Color32,
    pub track: Color32,
    pub ok: Color32,
    pub warn: Color32,
    pub bad: Color32,
}

const fn rgb(v: u32) -> Color32 {
    Color32::from_rgb((v >> 16) as u8, (v >> 8) as u8, v as u8)
}

impl Palette {
    pub const DARK: Self = Self {
        base: rgb(0x08080A),
        raised: rgb(0x141416),
        ink: rgb(0xF4F4F5),
        ink_2: rgb(0x96969C),
        ink_on: rgb(0xC7C7CC),
        edge: rgb(0x242426),
        control: rgb(0x6B6B70),
        hover: rgb(0x1B1B1D),
        selected: rgb(0x2E2E30),
        fill: rgb(0xF4F4F5),
        on_fill: rgb(0x08080A),
        track: rgb(0x3B3B3B),
        ok: rgb(0x7FBF8E),
        warn: rgb(0xD9B36A),
        bad: rgb(0xE07A7A),
    };
    pub const LIGHT: Self = Self {
        base: rgb(0xF3F3F7),
        raised: rgb(0xFDFDFF),
        ink: rgb(0x1A1A1B),
        ink_2: rgb(0x5C5C62),
        ink_on: rgb(0x3A3A40),
        edge: rgb(0xD9D9DD),
        control: rgb(0x85858B),
        hover: rgb(0xE6E6EB),
        selected: rgb(0xD7D7DC),
        fill: rgb(0x1A1A1B),
        on_fill: rgb(0xF3F3F7),
        track: rgb(0xCFCFD4),
        ok: rgb(0x2F6E42),
        warn: rgb(0x7A5A10),
        bad: rgb(0xA34446),
    };
}

/// What the settings of Plasma say. Read from kdeglobals: of the user, then of the system.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Wishes {
    pub light: bool,
    /// Size of the text against the usual 10 points.
    pub scale: f32,
    /// "Less motion": the speed of animations is 0.
    pub still: bool,
}

impl Default for Wishes {
    fn default() -> Self {
        Self {
            light: false,
            scale: 1.0,
            still: false,
        }
    }
}

impl Wishes {
    pub fn of_desktop() -> Self {
        let home = std::env::var_os("XDG_CONFIG_HOME")
            .map(PathBuf::from)
            .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".config")));
        let files = home.into_iter().chain([PathBuf::from("/etc/xdg")]);
        let texts: Vec<_> = files
            .filter_map(|d| std::fs::read_to_string(d.join("kdeglobals")).ok())
            .collect();
        Self::from_files(&texts)
    }

    /// The first file that has the key wins.
    fn from_files(files: &[String]) -> Self {
        let get = |group: &str, key: &str| files.iter().find_map(|f| value(f, group, key));
        let mut wishes = Self::default();
        if let Some(back) = get("Colors:Window", "BackgroundNormal") {
            let sum: u32 = back
                .split(',')
                .filter_map(|c| c.trim().parse::<u32>().ok())
                .take(3)
                .sum();
            wishes.light = sum > 3 * 128;
        } else if let Some(name) = get("General", "ColorScheme") {
            wishes.light = name.to_lowercase().contains("light");
        }
        if let Some(points) =
            get("General", "font").and_then(|f| f.split(',').nth(1)?.trim().parse::<f32>().ok())
            && points > 0.0
        {
            wishes.scale = (points / 10.0).clamp(0.9, 1.6);
        }
        wishes.still =
            get("KDE", "AnimationDurationFactor").and_then(|v| v.parse::<f32>().ok()) == Some(0.0);
        wishes
    }
}

fn value<'a>(file: &'a str, group: &str, key: &str) -> Option<&'a str> {
    let mut inside = false;
    for line in file.lines().map(str::trim) {
        if let Some(name) = line.strip_prefix('[') {
            inside = name.strip_suffix(']') == Some(group);
        } else if inside
            && let Some((k, v)) = line.split_once('=')
            && k.trim() == key
        {
            return Some(v.trim());
        }
    }
    None
}

// ---- type ----

/// Inter of the system in the three weights we use. Large sizes take its "Display" drawing.
pub fn fonts() -> Result<FontDefinitions, String> {
    let file = ["Inter Variable", "Noto Sans", "sans-serif"]
        .into_iter()
        .find_map(|family| {
            let out = Command::new("fc-match")
                .args(["-f", "%{family}\n%{file}", family])
                .output()
                .ok()?;
            let out = String::from_utf8(out.stdout).ok()?;
            let (found, file) = out.split_once('\n')?;
            (family == "sans-serif" || found.contains(family)).then(|| std::fs::read(file).ok())?
        })
        .ok_or("no font: fc-match found none")?;
    let mut all = FontDefinitions {
        font_data: Default::default(),
        families: Default::default(),
    };
    let data = FontData::from_owned(file);
    for (name, weight, optical) in [
        ("text", 400.0, 14.0),
        ("medium", 500.0, 14.0),
        ("title", 600.0, 28.0),
    ] {
        let mut font = data.clone();
        font.tweak.coords = VariationCoords::new([(b"wght", weight), (b"opsz", optical)]);
        all.font_data.insert(name.to_owned(), Arc::new(font));
        all.families
            .insert(FontFamily::Name(name.into()), vec![name.to_owned()]);
    }
    all.families
        .insert(FontFamily::Proportional, vec!["text".to_owned()]);
    all.families
        .insert(FontFamily::Monospace, vec!["text".to_owned()]);
    Ok(all)
}

pub fn text(size: f32) -> FontId {
    FontId::new(size, FontFamily::Name("text".into()))
}

pub fn medium(size: f32) -> FontId {
    FontId::new(size, FontFamily::Name("medium".into()))
}

pub fn title(size: f32) -> FontId {
    FontId::new(size, FontFamily::Name("title".into()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn contrast(a: Color32, b: Color32) -> f32 {
        let light = |c: Color32| {
            let part = |v: u8| {
                let v = f32::from(v) / 255.0;
                if v <= 0.04045 {
                    v / 12.92
                } else {
                    ((v + 0.055) / 1.055).powf(2.4)
                }
            };
            0.2126 * part(c.r()) + 0.7152 * part(c.g()) + 0.0722 * part(c.b())
        };
        let (a, b) = (light(a) + 0.05, light(b) + 0.05);
        a.max(b) / a.min(b)
    }

    #[test]
    fn words_and_edges_can_be_read() {
        for p in [Palette::DARK, Palette::LIGHT] {
            for surface in [p.base, p.raised, p.hover, p.selected] {
                assert!(contrast(p.ink, surface) >= 7.0);
                assert!(contrast(p.ink_on, surface) >= 4.5, "{p:?} {surface:?}");
            }
            for words in [p.ink_2, p.ok, p.warn, p.bad] {
                assert!(
                    contrast(words, p.base) >= 4.5 && contrast(words, p.raised) >= 4.5,
                    "{words:?}"
                );
            }
            assert!(contrast(p.control, p.base) >= 3.0);
            assert!(contrast(p.on_fill, p.fill) >= 7.0);
        }
    }

    #[test]
    fn the_desktop_is_listened_to() {
        let of = |s: &str| Wishes::from_files(&[s.to_owned()]);
        assert_eq!(of(""), Wishes::default());
        assert!(!of("[General]\nColorScheme=KinoluneOnyx\n").light);
        assert!(of("[Colors:Window]\nBackgroundNormal=243,243,247\n").light);
        assert!(!of("[Colors:View]\nBackgroundNormal=243,243,247\n").light);
        assert!(of("[KDE]\nAnimationDurationFactor=0\n").still);
        let large = of("[General]\nfont=Inter Variable,13,-1,5,400\n").scale;
        assert!((large - 1.3).abs() < 0.001);
        // The file of the user goes before the one of the system.
        let both = [
            "[General]\nfont=Inter,12,-1\n".to_owned(),
            "[General]\nfont=Inter,10,-1\n".to_owned(),
        ];
        assert!((Wishes::from_files(&both).scale - 1.2).abs() < 0.001);
    }
}
