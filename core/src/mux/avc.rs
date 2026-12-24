//! H.264: Annex B start codes to length-prefixed NAL units, and the `avc1` entry.

use super::{put_box, unsupported, Result};

const NAL_SLICE: u8 = 1;
const NAL_IDR: u8 = 5;
const NAL_SEI: u8 = 6;
const NAL_SPS: u8 = 7;
const NAL_PPS: u8 = 8;
const NAL_AUD: u8 = 9;
const NAL_FILLER: u8 = 12;

/// The NAL units of an Annex B byte stream.
fn nal_units(b: &[u8]) -> Vec<&[u8]> {
    let mut starts = Vec::new();
    let mut i = 0;
    while i + 3 <= b.len() {
        match b[i + 2] {
            0 => i += 1,
            1 if b[i] == 0 && b[i + 1] == 0 => {
                starts.push(i + 3);
                i += 3;
            }
            _ => i += 3,
        }
    }
    let mut out = Vec::with_capacity(starts.len());
    for (n, &s) in starts.iter().enumerate() {
        let mut end = starts.get(n + 1).map_or(b.len(), |next| next - 3);
        // zeros before the next start code are padding: a NAL never ends in one
        while end > s && b[end - 1] == 0 {
            end -= 1;
        }
        if end > s {
            out.push(&b[s..end]);
        }
    }
    out
}

/// Turns access units into MP4 samples, gathering the parameter sets.
#[derive(Default)]
pub(crate) struct Converter {
    sps: Vec<Vec<u8>>,
    pps: Vec<Vec<u8>>,
    /// The sets above went into the sample entry; later ones can't join them.
    fixed: bool,
    /// The stream switched sets, so samples carry their own from then on.
    in_band: bool,
}

pub(crate) struct Picture {
    pub data: Vec<u8>,
    pub sync: bool,
}

impl Converter {
    /// `None` for a unit that holds no picture, or comes before the parameter
    /// sets needed to decode it.
    pub fn convert(&mut self, unit: &[u8]) -> Result<Option<Picture>> {
        let nals = nal_units(unit);
        let kind = |n: &[u8]| n[0] & 0x1f;
        if nals.iter().filter(|n| kind(n) == NAL_AUD).count() > 1 {
            return unsupported("several pictures under one timestamp");
        }
        for n in &nals {
            let set = match kind(n) {
                NAL_SPS => &mut self.sps,
                NAL_PPS => &mut self.pps,
                _ => continue,
            };
            if !set.iter().any(|s| s == n) {
                if self.fixed {
                    self.in_band = true;
                } else {
                    set.push(n.to_vec());
                }
            }
        }
        if !nals
            .iter()
            .any(|n| (NAL_SLICE..=NAL_IDR).contains(&kind(n)))
            || self.sps.is_empty()
            || self.pps.is_empty()
        {
            return Ok(None);
        }
        self.fixed = true;

        let mut data = Vec::with_capacity(unit.len() + 16);
        let mut sync = false;
        for n in nals {
            match kind(n) {
                NAL_AUD | NAL_FILLER => continue,
                NAL_SPS | NAL_PPS if !self.in_band => continue,
                NAL_IDR => sync = true,
                NAL_SEI => sync |= has_recovery_point(n),
                _ => {}
            }
            data.extend_from_slice(&(n.len() as u32).to_be_bytes());
            data.extend_from_slice(n);
        }
        Ok(Some(Picture { data, sync }))
    }

    /// The `avc1` box, with the picture's width and height. Call once a picture
    /// has converted.
    pub fn sample_entry(&self) -> Result<(Vec<u8>, u16, u16)> {
        let sps = &self.sps[0];
        let Some(info) = parse_sps(sps) else {
            return unsupported("unreadable H.264 parameters");
        };
        if self.sps.len() > 31 || self.pps.len() > 255 {
            return unsupported("too many H.264 parameter sets");
        }
        let mut out = Vec::new();
        put_box(&mut out, b"avc1", |b| {
            b.extend_from_slice(&[0, 0, 0, 0, 0, 0, 0, 1]);
            b.extend_from_slice(&[0; 16]);
            b.extend_from_slice(&info.width.to_be_bytes());
            b.extend_from_slice(&info.height.to_be_bytes());
            b.extend_from_slice(&0x0048_0000u32.to_be_bytes()); // 72 dpi
            b.extend_from_slice(&0x0048_0000u32.to_be_bytes());
            b.extend_from_slice(&[0; 4]);
            b.extend_from_slice(&1u16.to_be_bytes());
            b.extend_from_slice(&[0; 32]);
            b.extend_from_slice(&[0, 24, 0xff, 0xff]);
            put_box(b, b"avcC", |b| {
                b.extend_from_slice(&[1, sps[1], sps[2], sps[3], 0xff]);
                b.push(0xe0 | self.sps.len() as u8);
                for s in &self.sps {
                    b.extend_from_slice(&(s.len() as u16).to_be_bytes());
                    b.extend_from_slice(s);
                }
                b.push(self.pps.len() as u8);
                for p in &self.pps {
                    b.extend_from_slice(&(p.len() as u16).to_be_bytes());
                    b.extend_from_slice(p);
                }
                if is_high(sps[1]) {
                    b.push(0xfc | info.chroma);
                    b.push(0xf8 | info.luma_depth);
                    b.push(0xf8 | info.chroma_depth);
                    b.push(0);
                }
            });
        });
        Ok((out, info.width, info.height))
    }
}

/// An SEI recovery point: open-GOP streams restart on these rather than on an IDR.
fn has_recovery_point(nal: &[u8]) -> bool {
    const RECOVERY_POINT: usize = 6;
    let mut b = &nal[1..];
    let varint = |b: &mut &[u8]| {
        let mut n = 0;
        while let Some((&x, rest)) = b.split_first() {
            *b = rest;
            n += x as usize;
            if x != 0xff {
                break;
            }
        }
        n
    };
    while b.len() > 2 {
        let kind = varint(&mut b);
        let size = varint(&mut b);
        if kind == RECOVERY_POINT {
            return true;
        }
        b = b.get(size..).unwrap_or_default();
    }
    false
}

fn is_high(profile: u8) -> bool {
    matches!(profile, 100 | 110 | 122 | 144)
}

struct SpsInfo {
    width: u16,
    height: u16,
    chroma: u8,
    /// Bits per sample, less 8.
    luma_depth: u8,
    chroma_depth: u8,
}

struct Bits {
    data: Vec<u8>,
    pos: usize,
}

impl Bits {
    /// The payload of `nal` with its emulation prevention bytes taken out.
    fn new(nal: &[u8]) -> Self {
        let mut data = Vec::with_capacity(nal.len());
        let mut zeros = 0;
        for &x in &nal[1..] {
            if zeros >= 2 && x == 3 {
                zeros = 0;
                continue;
            }
            zeros = if x == 0 { zeros + 1 } else { 0 };
            data.push(x);
        }
        Self { data, pos: 0 }
    }

    fn bit(&mut self) -> Option<u32> {
        let x = *self.data.get(self.pos / 8)?;
        let v = x >> (7 - self.pos % 8) & 1;
        self.pos += 1;
        Some(v.into())
    }

    fn bits(&mut self, n: u32) -> Option<u32> {
        (0..n).try_fold(0, |v, _| Some(v << 1 | self.bit()?))
    }

    /// Unsigned Exp-Golomb.
    fn ue(&mut self) -> Option<u32> {
        let mut zeros = 0;
        while self.bit()? == 0 {
            zeros += 1;
            if zeros > 31 {
                return None;
            }
        }
        Some(((1u64 << zeros) - 1) as u32 + self.bits(zeros)?)
    }

    fn se(&mut self) -> Option<i32> {
        let v = self.ue()? as i64;
        Some((if v & 1 == 1 { (v + 1) / 2 } else { -(v / 2) }) as i32)
    }
}

fn parse_sps(sps: &[u8]) -> Option<SpsInfo> {
    let mut b = Bits::new(sps);
    let profile = b.bits(8)? as u8;
    b.bits(16)?; // constraints, level
    b.ue()?; // id
    let (mut chroma, mut luma_depth, mut chroma_depth, mut planes) = (1, 0, 0, 0);
    if matches!(
        profile,
        100 | 110 | 122 | 244 | 44 | 83 | 86 | 118 | 128 | 138 | 139 | 134 | 135
    ) {
        chroma = b.ue()?;
        if chroma == 3 {
            planes = b.bit()?;
        }
        luma_depth = b.ue()?;
        chroma_depth = b.ue()?;
        b.bit()?;
        if b.bit()? == 1 {
            for i in 0..if chroma == 3 { 12 } else { 8 } {
                if b.bit()? == 1 {
                    skip_scaling_list(&mut b, if i < 6 { 16 } else { 64 })?;
                }
            }
        }
    }
    b.ue()?; // log2_max_frame_num
    match b.ue()? {
        0 => {
            b.ue()?;
        }
        1 => {
            b.bit()?;
            b.se()?;
            b.se()?;
            for _ in 0..b.ue()?.min(255) {
                b.se()?;
            }
        }
        _ => {}
    }
    b.ue()?; // reference frames
    b.bit()?;
    let width = b.ue()?.checked_add(1)?.checked_mul(16)?;
    let units = b.ue()?.checked_add(1)?;
    let frame_only = b.bit()?;
    if frame_only == 0 {
        b.bit()?;
    }
    b.bit()?;
    let height = units.checked_mul(16 * (2 - frame_only))?;
    let mut crop = [0; 4];
    if b.bit()? == 1 {
        for c in &mut crop {
            *c = b.ue()?;
        }
    }
    let array = if planes == 1 { 0 } else { chroma };
    let unit_x = if matches!(array, 1 | 2) { 2 } else { 1 };
    let unit_y = if array == 1 { 2 } else { 1 } * (2 - frame_only);
    let [left, right, top, bottom] = crop;
    let width = width.checked_sub(left.checked_add(right)?.checked_mul(unit_x)?)?;
    let height = height.checked_sub(top.checked_add(bottom)?.checked_mul(unit_y)?)?;
    Some(SpsInfo {
        width: width.try_into().ok().filter(|&w| w > 0)?,
        height: height.try_into().ok().filter(|&h| h > 0)?,
        chroma: u8::try_from(chroma).ok().filter(|&c| c <= 3)?,
        luma_depth: u8::try_from(luma_depth).ok().filter(|&d| d <= 6)?,
        chroma_depth: u8::try_from(chroma_depth).ok().filter(|&d| d <= 6)?,
    })
}

fn skip_scaling_list(b: &mut Bits, size: usize) -> Option<()> {
    let (mut last, mut next) = (8i32, 8i32);
    for _ in 0..size {
        if next != 0 {
            next = (last + b.se()? + 256) & 255;
        }
        if next != 0 {
            last = next;
        }
    }
    Some(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// High profile, 1920x1080 (1088 coded, cropped).
    const SPS: &[u8] = &[
        0x67, 0x64, 0x00, 0x28, 0xac, 0xd9, 0x40, 0x78, 0x02, 0x27, 0xe5, 0xc0, 0x44, 0x00, 0x00,
        0x03, 0x00, 0x04, 0x00, 0x00, 0x03, 0x00, 0xf0, 0x3c, 0x60, 0xc6, 0x58,
    ];

    #[test]
    fn reads_the_picture_size() {
        let i = parse_sps(SPS).unwrap();
        assert_eq!((i.width, i.height, i.chroma), (1920, 1080, 1));
        assert!(parse_sps(&SPS[..6]).is_none());
    }

    #[test]
    fn splits_on_both_start_codes() {
        let b = [
            0, 0, 0, 1, 9, 0xf0, 0, 0, 1, 0x65, 0, 0, 3, 1, 0, 0, 0, 1, 1, 7,
        ];
        assert_eq!(
            nal_units(&b),
            [&[9, 0xf0][..], &[0x65, 0, 0, 3, 1], &[1, 7]]
        );
    }

    #[test]
    fn keeps_parameter_sets_in_samples_only_once_they_change() {
        let unit = |sps: &[u8], pps: &[u8], slice: &[u8]| {
            [&[0, 0, 0, 1][..], sps, &[0, 0, 1], pps, &[0, 0, 1], slice].concat()
        };
        let other = [&SPS[..3], &[0x29], &SPS[4..]].concat();
        let mut c = Converter::default();
        let p = c.convert(&unit(SPS, &[0x68, 1], &[0x65, 9])).unwrap();
        assert_eq!(p.unwrap().data, [0, 0, 0, 2, 0x65, 9]);
        let p = c.convert(&unit(SPS, &[0x68, 1], &[0x41, 9])).unwrap();
        assert!(!p.unwrap().sync);
        let p = c.convert(&unit(&other, &[0x68, 1], &[0x65, 9])).unwrap();
        assert!(p.unwrap().data.len() > other.len());
        // back to the first sets: the decoder has to be told
        let p = c.convert(&unit(SPS, &[0x68, 1], &[0x65, 9])).unwrap();
        assert!(p.unwrap().data.len() > SPS.len());
    }
}
