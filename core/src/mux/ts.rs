//! MPEG-TS demuxer for what HLS puts in it: one program, H.264 and ADTS AAC.

use std::collections::{HashMap, VecDeque};

use super::adts::{self, Splitter};
use super::avc::Converter;
use super::{reader::Reader, unsupported, Media, Result, Sample, Source, Track, Want, CLOCK};

const PACKET: usize = 188;
const SYNC: u8 = 0x47;
/// How far to look for packets past bytes that aren't any.
const MAX_JUNK: usize = 1024 * 1024;

/// Carries 33-bit timestamps past the point they wrap at, every 26.5 hours.
#[derive(Default)]
pub(crate) struct Clock(Option<i64>);

impl Clock {
    pub fn unwrap(&mut self, ts: i64) -> i64 {
        let last = self.0.unwrap_or(ts & 0x1_ffff_ffff);
        let t = last + signed33(ts.wrapping_sub(last));
        self.0 = Some(t);
        t
    }
}

fn signed33(v: i64) -> i64 {
    v << 31 >> 31
}

enum Codec {
    Avc(Converter),
    Aac(Splitter),
}

struct Unit {
    dts: i64,
    cts: i64,
    data: Vec<u8>,
}

struct Stream {
    codec: Codec,
    /// The PES packet being put together.
    pes: Vec<u8>,
    /// Finished, but the next packet may carry on with it.
    held: Option<Unit>,
}

/// A PSI table being put together from packets.
#[derive(Default)]
struct Section(Vec<u8>);

impl Section {
    fn feed(&mut self, starts: bool, payload: &[u8]) -> Option<Vec<u8>> {
        if starts {
            let skip = 1 + *payload.first()? as usize;
            self.0 = payload.get(skip..)?.to_vec();
        } else if !self.0.is_empty() {
            self.0.extend_from_slice(payload);
        }
        if self.0.len() < 3 {
            return None;
        }
        let len = 3 + ((self.0[1] as usize & 15) << 8 | self.0[2] as usize);
        if self.0.len() < len {
            return None;
        }
        let mut s = std::mem::take(&mut self.0);
        s.truncate(len);
        Some(s)
    }
}

pub(crate) struct TsSource {
    r: Reader,
    want: Want,
    pat: Section,
    pmt: Section,
    pmt_pid: Option<u16>,
    pids: HashMap<u16, usize>,
    streams: Vec<Stream>,
    tracks: Vec<Track>,
    clock: Clock,
    out: VecDeque<Sample>,
    ended: bool,
}

impl TsSource {
    pub fn new(r: Reader, want: Want) -> Self {
        Self {
            r,
            want,
            pat: Section::default(),
            pmt: Section::default(),
            pmt_pid: None,
            pids: HashMap::new(),
            streams: vec![],
            tracks: vec![],
            clock: Clock::default(),
            out: VecDeque::new(),
            ended: false,
        }
    }

    /// The next packet, past anything between packets: some sites put an image
    /// header in front of each segment.
    fn packet(&mut self) -> Result<Option<[u8; PACKET]>> {
        let mut skipped = 0;
        loop {
            let b = self.r.peek(PACKET * 3)?;
            let Some(p) = b.first_chunk::<PACKET>() else {
                return Ok(None);
            };
            if p[0] == SYNC {
                let p = *p;
                self.r.skip(PACKET);
                return Ok(Some(p));
            }
            let aligned =
                |i: usize| (0..3).all(|n| b.get(i + n * PACKET).is_none_or(|&x| x == SYNC));
            let window = PACKET.min(b.len());
            let step = (1..window).find(|&i| aligned(i)).unwrap_or(window);
            self.r.skip(step);
            skipped += step;
            if skipped > MAX_JUNK {
                return unsupported("not a transport stream");
            }
        }
    }

    fn read(&mut self, p: &[u8; PACKET]) -> Result<()> {
        let damaged = p[1] & 0x80 != 0;
        let starts = p[1] & 0x40 != 0;
        let pid = (p[1] as u16 & 0x1f) << 8 | p[2] as u16;
        let has_payload = p[3] & 0x10 != 0;
        if damaged || !has_payload {
            return Ok(());
        }
        let from = if p[3] & 0x20 != 0 {
            5 + p[4] as usize
        } else {
            4
        };
        let Some(payload) = p.get(from..).filter(|b| !b.is_empty()) else {
            return Ok(());
        };
        if pid == 0 {
            if let Some(s) = self.pat.feed(starts, payload) {
                self.read_pat(&s);
            }
        } else if self.pmt_pid == Some(pid) {
            if let Some(s) = self.pmt.feed(starts, payload) {
                self.read_pmt(&s)?;
            }
        } else if let Some(&i) = self.pids.get(&pid) {
            if p[3] & 0xc0 != 0 {
                return unsupported("the stream is scrambled");
            }
            if starts {
                self.end_pes(i)?;
            } else if self.streams[i].pes.is_empty() {
                return Ok(()); // joined partway through a packet
            }
            self.streams[i].pes.extend_from_slice(payload);
        }
        Ok(())
    }

    fn read_pat(&mut self, s: &[u8]) {
        if s[0] != 0 || s.len() < 12 {
            return;
        }
        let first = s[8..s.len() - 4]
            .as_chunks::<4>()
            .0
            .iter()
            .find(|e| e[0] != 0 || e[1] != 0);
        if let Some(e) = first {
            let pid = (e[2] as u16 & 0x1f) << 8 | e[3] as u16;
            if self.pmt_pid != Some(pid) {
                self.pmt_pid = Some(pid);
                self.pmt = Section::default();
            }
        }
    }

    fn read_pmt(&mut self, s: &[u8]) -> Result<()> {
        if s[0] != 2 || s.len() < 16 {
            return Ok(());
        }
        let end = s.len() - 4;
        let mut at = 12 + ((s[10] as usize & 15) << 8 | s[11] as usize);
        let mut pids = HashMap::new();
        // a splice may renumber the streams: the nth of a kind stays the nth
        let mut seen = [0usize; 2];
        while at + 5 <= end {
            let kind = s[at];
            let pid = (s[at + 1] as u16 & 0x1f) << 8 | s[at + 2] as u16;
            let info = (s[at + 3] as usize & 15) << 8 | s[at + 4] as usize;
            let descriptors = s.get(at + 5..(at + 5 + info).min(end)).unwrap_or_default();
            at += 5 + info;
            let media = match kind {
                0x1b => Media::Video,
                0x0f => Media::Audio,
                0x01 | 0x02 | 0x10 | 0x24 | 0x33 | 0x42 | 0xdb if self.want.video => {
                    return unsupported(format!("video type {kind:#04x}"));
                }
                0x03 | 0x04 | 0x11 | 0x1c | 0x81 | 0x82 | 0x87 | 0x8a | 0xc1 | 0xcf
                    if self.want.audio =>
                {
                    return unsupported(format!("sound type {kind:#04x}"));
                }
                0x06 if self.want.audio && is_private_media(descriptors) => {
                    return unsupported("a codec in a private stream");
                }
                _ => continue,
            };
            let wanted = match media {
                Media::Video => self.want.video,
                Media::Audio => self.want.audio,
            };
            if !wanted {
                continue;
            }
            let nth = seen[media as usize];
            seen[media as usize] += 1;
            let known = (0..self.tracks.len())
                .filter(|&i| self.tracks[i].media == media)
                .nth(nth);
            pids.insert(pid, known.unwrap_or_else(|| self.add_track(media)));
        }
        if pids != self.pids {
            for i in 0..self.streams.len() {
                self.end_pes(i)?;
            }
            self.pids = pids;
        }
        Ok(())
    }

    fn add_track(&mut self, media: Media) -> usize {
        let (codec, track) = match media {
            Media::Audio => (Codec::Aac(Splitter::default()), adts::new_track()),
            Media::Video => (
                Codec::Avc(Converter::default()),
                Track {
                    media,
                    timescale: CLOCK as u32,
                    entry: vec![],
                    width: 0,
                    height: 0,
                    edit: 0,
                    timed: true,
                    steady: false,
                },
            ),
        };
        self.streams.push(Stream {
            codec,
            pes: vec![],
            held: None,
        });
        self.tracks.push(track);
        self.tracks.len() - 1
    }

    /// The PES packet of stream `i` is complete.
    fn end_pes(&mut self, i: usize) -> Result<()> {
        let pes = std::mem::take(&mut self.streams[i].pes);
        if pes.len() < 9 || pes[..3] != [0, 0, 1] {
            return Ok(());
        }
        let stated = (pes[4] as usize) << 8 | pes[5] as usize;
        let end = if stated == 0 {
            pes.len()
        } else {
            pes.len().min(6 + stated)
        };
        let Some(data) = pes.get(9 + pes[8] as usize..end) else {
            return Ok(());
        };
        let stamp = |at: usize| -> Option<i64> {
            let b = pes.get(at..at + 5)?;
            Some(
                (b[0] as i64 >> 1 & 7) << 30
                    | (b[1] as i64) << 22
                    | (b[2] as i64 >> 1) << 15
                    | (b[3] as i64) << 7
                    | b[4] as i64 >> 1,
            )
        };
        let pts = (pes[7] & 0x80 != 0).then(|| stamp(9)).flatten();
        let dts = (pes[7] & 0x40 != 0).then(|| stamp(14)).flatten().or(pts);
        let (Some(pts), Some(dts)) = (pts, dts) else {
            if let Some(h) = &mut self.streams[i].held {
                h.data.extend_from_slice(data);
            }
            return Ok(());
        };
        let unit = Unit {
            dts: self.clock.unwrap(dts),
            cts: signed33(pts - dts),
            data: data.to_vec(),
        };
        match self.streams[i].held.replace(unit) {
            Some(done) => self.emit(i, done),
            None => Ok(()),
        }
    }

    fn emit(&mut self, i: usize, unit: Unit) -> Result<()> {
        let track = &mut self.tracks[i];
        match &mut self.streams[i].codec {
            Codec::Aac(s) => s.feed(
                i,
                track,
                &unit.data,
                Some(unit.dts + unit.cts),
                &mut self.out,
            ),
            Codec::Avc(c) => {
                if let Some(p) = c.convert(&unit.data)? {
                    if track.entry.is_empty() {
                        let (entry, w, h) = c.sample_entry()?;
                        track.entry = entry;
                        track.width = (w as u32) << 16;
                        track.height = (h as u32) << 16;
                    }
                    self.out.push_back(Sample {
                        track: i,
                        dts: unit.dts,
                        cts: unit.cts,
                        duration: 0,
                        sync: p.sync,
                        data: p.data,
                    });
                }
                Ok(())
            }
        }
    }
}

/// Whether a private stream's descriptors name a codec (Dolby, DTS, Opus…)
/// rather than subtitles or data.
fn is_private_media(mut d: &[u8]) -> bool {
    while let [tag, len, rest @ ..] = d {
        let body = rest.get(..*len as usize).unwrap_or(rest);
        match tag {
            0x6a | 0x7a | 0x7b | 0x7c => return true,
            0x05 if matches!(
                body.get(..4),
                Some(b"AC-3" | b"EAC3" | b"Opus" | b"HEVC" | b"AV01" | b"DTS1" | b"DTS2" | b"DTS3")
            ) =>
            {
                return true;
            }
            _ => {}
        }
        d = &rest[body.len()..];
    }
    false
}

impl Source for TsSource {
    fn next(&mut self) -> Result<Option<Sample>> {
        loop {
            if let Some(s) = self.out.pop_front() {
                return Ok(Some(s));
            }
            if self.ended {
                return Ok(None);
            }
            match self.packet()? {
                Some(p) => self.read(&p)?,
                None => {
                    self.ended = true;
                    for i in 0..self.streams.len() {
                        self.end_pes(i)?;
                        if let Some(u) = self.streams[i].held.take() {
                            self.emit(i, u)?;
                        }
                    }
                }
            }
        }
    }

    fn track(&self, index: usize) -> &Track {
        &self.tracks[index]
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn timestamps_carry_past_the_wrap() {
        let mut c = Clock::default();
        let top = (1i64 << 33) - 100;
        assert_eq!(c.unwrap(top), top);
        assert_eq!(c.unwrap(50), top + 150);
        assert_eq!(c.unwrap(20), top + 120); // back a little, not around again
    }
}
