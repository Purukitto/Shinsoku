//! AAC in ADTS frames: inside MPEG-TS, or on its own as HLS packed audio.

use std::collections::VecDeque;

use super::ts::Clock;
use super::{put_box, reader::Reader, unsupported, Media, Result, Sample, Source, Track, CLOCK};

const RATES: [u32; 13] = [
    96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025, 8_000,
    7_350,
];
const FRAME_SAMPLES: u32 = 1024;
const HEADER: usize = 7;

struct Frame {
    header: usize,
    len: usize,
    /// Object type, rate index and channel configuration.
    config: (u8, u8, u8),
    single: bool,
}

/// The ADTS frame header at the start of `b`.
fn frame(b: &[u8]) -> Option<Frame> {
    // sync word, and the layer bits that tell AAC from MP3
    if b.len() < HEADER || b[0] != 0xff || b[1] & 0xf6 != 0xf0 {
        return None;
    }
    let header = if b[1] & 1 == 0 { 9 } else { HEADER };
    let len = (b[3] as usize & 3) << 11 | (b[4] as usize) << 3 | b[5] as usize >> 5;
    let rate = b[2] >> 2 & 15;
    if len <= header || rate as usize >= RATES.len() {
        return None;
    }
    Some(Frame {
        header,
        len,
        config: ((b[2] >> 6) + 1, rate, (b[2] & 1) << 2 | b[3] >> 6),
        single: b[6] & 3 == 0,
    })
}

pub(crate) fn looks_like(head: &[u8]) -> bool {
    head.starts_with(b"ID3") || frame(head).is_some()
}

pub(crate) fn new_track() -> Track {
    Track {
        media: Media::Audio,
        timescale: 48_000,
        entry: vec![],
        width: 0,
        height: 0,
        edit: 0,
        timed: true,
        steady: true,
    }
}

/// Splits a run of ADTS bytes into samples.
#[derive(Default)]
pub(crate) struct Splitter {
    /// Start of a frame the last bytes ended in.
    rest: Vec<u8>,
    config: Option<(u8, u8, u8)>,
    next: i64,
}

impl Splitter {
    /// Add `data`, whose first frame to begin in it plays at `pts` (90 kHz).
    pub fn feed(
        &mut self,
        index: usize,
        track: &mut Track,
        data: &[u8],
        pts: Option<i64>,
        out: &mut VecDeque<Sample>,
    ) -> Result<()> {
        let carried = self.rest.len();
        self.rest.extend_from_slice(data);
        let buf = std::mem::take(&mut self.rest);
        let mut pts = pts;
        let mut at = 0;
        while buf.len() - at >= HEADER {
            let Some(f) = frame(&buf[at..]) else {
                at += 1;
                continue;
            };
            if buf.len() - at < f.len {
                break;
            }
            self.configure(track, &f)?;
            if at >= carried {
                if let Some(p) = pts.take() {
                    self.next = p * track.timescale as i64 / CLOCK;
                }
            }
            out.push_back(Sample {
                track: index,
                dts: self.next,
                cts: 0,
                duration: FRAME_SAMPLES,
                sync: true,
                data: buf[at + f.header..at + f.len].to_vec(),
            });
            self.next += FRAME_SAMPLES as i64;
            at += f.len;
        }
        self.rest.extend_from_slice(&buf[at..]);
        Ok(())
    }

    fn configure(&mut self, track: &mut Track, f: &Frame) -> Result<()> {
        if !f.single {
            return unsupported("AAC with several blocks in a frame");
        }
        if self.config == Some(f.config) {
            return Ok(());
        }
        if self.config.is_some() {
            return unsupported("the sound's format changes partway");
        }
        let (object, rate_index, channels) = f.config;
        if channels == 0 {
            return unsupported("AAC with its own channel layout");
        }
        track.timescale = RATES[rate_index as usize];
        track.entry = sample_entry(object, rate_index, channels);
        self.config = Some(f.config);
        Ok(())
    }
}

fn sample_entry(object: u8, rate_index: u8, channels: u8) -> Vec<u8> {
    let rate = RATES[rate_index as usize];
    let count: u16 = if channels == 7 { 8 } else { channels.into() };
    let config =
        ((object as u16) << 11 | (rate_index as u16) << 7 | (channels as u16) << 3).to_be_bytes();
    let mut out = Vec::new();
    put_box(&mut out, b"mp4a", |b| {
        b.extend_from_slice(&[0, 0, 0, 0, 0, 0, 0, 1]);
        b.extend_from_slice(&[0; 8]);
        b.extend_from_slice(&count.to_be_bytes());
        b.extend_from_slice(&16u16.to_be_bytes());
        b.extend_from_slice(&[0; 4]);
        // 16.16, so rates past 65535 don't fit and are left to the AAC config
        let field = if rate > 0xffff { 0 } else { rate << 16 };
        b.extend_from_slice(&field.to_be_bytes());
        put_box(b, b"esds", |b| {
            b.extend_from_slice(&[0; 4]);
            b.extend_from_slice(&[0x03, 25, 0, 0, 0]); // ES descriptor
            b.extend_from_slice(&[0x04, 17, 0x40, 0x15]); // decoder config: AAC, audio
            b.extend_from_slice(&[0; 11]); // buffer size, bitrates: not stated
            b.extend_from_slice(&[0x05, 2]);
            b.extend_from_slice(&config);
            b.extend_from_slice(&[0x06, 1, 2]);
        });
    });
    out
}

const TIMESTAMP_OWNER: &[u8] = b"com.apple.streaming.transportStreamTimestamp\0";

/// Packed audio: ADTS frames, with an ID3 tag giving the time at each segment.
pub(crate) struct PackedSource {
    r: Reader,
    track: Track,
    splitter: Splitter,
    clock: Clock,
    pts: Option<i64>,
    out: VecDeque<Sample>,
}

impl PackedSource {
    pub fn new(r: Reader) -> Self {
        let mut track = new_track();
        track.timed = false;
        Self {
            r,
            track,
            splitter: Splitter::default(),
            clock: Clock::default(),
            pts: None,
            out: VecDeque::new(),
        }
    }
}

impl Source for PackedSource {
    fn next(&mut self) -> Result<Option<Sample>> {
        loop {
            if let Some(s) = self.out.pop_front() {
                return Ok(Some(s));
            }
            let b = self.r.peek(10)?;
            if b.len() < 10 {
                return Ok(None);
            }
            if b.starts_with(b"ID3") {
                let size = b[6..10]
                    .iter()
                    .fold(0, |n, &x| n << 7 | (x & 0x7f) as usize);
                let tag = self.r.peek(10 + size)?;
                let tag = &tag[..tag.len().min(10 + size)];
                let len = tag.len();
                let stamp = tag
                    .windows(TIMESTAMP_OWNER.len())
                    .position(|w| w == TIMESTAMP_OWNER)
                    .and_then(|i| tag.get(i + TIMESTAMP_OWNER.len()..)?.first_chunk::<8>());
                if let Some(t) = stamp {
                    self.pts = Some(self.clock.unwrap(i64::from_be_bytes(*t)));
                    self.track.timed = true;
                }
                self.r.skip(len);
                continue;
            }
            let Some(f) = frame(b) else {
                return unsupported("not an AAC stream");
            };
            let b = self.r.peek(f.len)?;
            if b.len() < f.len {
                return Ok(None);
            }
            self.splitter.feed(
                0,
                &mut self.track,
                &b[..f.len],
                self.pts.take(),
                &mut self.out,
            )?;
            self.r.skip(f.len);
        }
    }

    fn track(&self, _: usize) -> &Track {
        &self.track
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_a_frame_header() {
        // AAC-LC, 44.1 kHz, stereo, 371 bytes
        let f = frame(&[0xff, 0xf1, 0x50, 0x80, 0x2e, 0x7f, 0xfc]).unwrap();
        assert_eq!((f.header, f.len, f.config), (7, 371, (2, 4, 2)));
        assert!(f.single);
        // an MP3 frame shares the sync word
        assert!(frame(&[0xff, 0xfb, 0x90, 0x64, 0, 0, 0]).is_none());
    }
}
