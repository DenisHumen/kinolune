// SPDX-License-Identifier: MPL-2.0
//! The glass moon of the start screen. Its pictures are already in the image for Plymouth
//! (distro/branding/plymouth): the light in the glass shows how far the installation is.

use std::collections::BTreeMap;
use std::path::PathBuf;

use egui::{Color32, ColorImage, Context, Pos2, Rect, TextureHandle, TextureOptions, Ui, pos2};

/// The still picture of the start screen, and the one where light fills the whole glass.
pub const REST: f32 = 16.0;
pub const FULL: f32 = 30.0;

pub struct Moon {
    folder: PathBuf,
    pictures: BTreeMap<u32, Option<TextureHandle>>,
}

impl Moon {
    pub fn new(folder: PathBuf) -> Self {
        Self {
            folder,
            pictures: BTreeMap::new(),
        }
    }

    pub fn system() -> Self {
        Self::new("/usr/share/plymouth/themes/kinolune/2x".into())
    }

    fn picture(&mut self, ctx: &Context, n: u32) -> Option<&TextureHandle> {
        // Two neighbours are enough: the light moves slowly.
        self.pictures.retain(|&k, _| k.abs_diff(n) <= 1);
        let folder = &self.folder;
        self.pictures
            .entry(n)
            .or_insert_with(|| {
                let picture = image::open(folder.join(format!("moon-{n:02}.png")))
                    .ok()?
                    .to_rgb8();
                let size = [picture.width() as usize, picture.height() as usize];
                let picture = ColorImage::from_rgb(size, picture.as_raw());
                Some(ctx.load_texture(format!("moon-{n}"), picture, TextureOptions::LINEAR))
            })
            .as_ref()
    }

    /// `light` is the number of the picture; between two of them they cross-fade. Without the
    /// pictures the place stays black.
    pub fn paint(&mut self, ui: &Ui, rect: Rect, light: f32) {
        let all = Rect::from_min_max(Pos2::ZERO, pos2(1.0, 1.0));
        let (n, part) = (light.max(0.0) as u32, light.max(0.0).fract());
        for (n, alpha) in [(n, 1.0), (n + 1, part)] {
            if alpha > 0.0
                && let Some(t) = self.picture(ui.ctx(), n)
            {
                ui.painter().image(
                    t.id(),
                    rect,
                    all,
                    Color32::from_white_alpha((alpha * 255.0) as u8),
                );
            }
        }
    }
}
