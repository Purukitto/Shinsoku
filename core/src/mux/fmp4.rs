//! Fragmented MP4 demuxer: init segments and `moof`/`mdat` pairs, joined end to end.

use std::collections::{HashMap, VecDeque};
use std::fs::File;
use std::io::{BufReader, Read, Seek, SeekFrom};
use std::path::Path;

use super::{unsupported, Media, MuxError, Result, Sample, Source, Track, Want};

/// Largest index box held in memory; real ones are a few hundred kB at most.
const MAX_INDEX: u64 = 64 * 1024 * 1024;

pub(crate) fn looks_like(head: &[u8]) -> bool {
    head.get(4..8).is_some_and(|k| {
        matches!(
            k,
            b"ftyp" | b"styp" | b"moov" | b"moof" | b"sidx" | b"emsg" | b"free" | b"prft"
        )
    })
}

fn broken() -> MuxError {
    MuxError::Unsupported("damaged MP4 segment".into())
}

/// Big-endian fields off the front of a box.
struct Fields<'a>(&'a [u8]);

impl<'a> Fields<'a> {
    fn take(&mut self, n: usize) -> Result<&'a [u8]> {
        if self.0.len() < n {
            return Err(broken());
        }
        let (a, b) = self.0.split_at(n);
        self.0 = b;
        Ok(a)
    }

    fn u32(&mut self) -> Result<u32> {
        let b = self.take(4)?;
        Ok(u32::from_be_bytes([b[0], b[1], b[2], b[3]]))
    }

    fn u64(&mut self) -> Result<u64> {
        Ok((self.u32()? as u64) << 32 | self.u32()? as u64)
    }

    /// Version and flags.
    fn head(&mut self) -> Result<(u8, u32)> {
        let v = self.u32()?;
        Ok(((v >> 24) as u8, v & 0xff_ffff))
    }

    /// 64 bits in version 1 of a box, 32 in version 0.
    fn sized(&mut self, version: u8) -> Result<u64> {
        if version == 1 {
            self.u64()
        } else {
            Ok(self.u32()? as u64)
        }
    }
}

/// The boxes in `b`, each with its type and body.
fn boxes(mut b: &[u8]) -> Vec<(&[u8], &[u8])> {
    let mut out = Vec::new();
    while b.len() >= 8 {
        let size = u32::from_be_bytes([b[0], b[1], b[2], b[3]]) as usize;
        let size = if size == 0 { b.len() } else { size };
        if size < 8 || size > b.len() {
            break;
        }
        out.push((&b[4..8], &b[8..size]));
        b = &b[size..];
    }
    out
}

/// The body of the box at `path` inside `b`.
fn find<'a>(b: &'a [u8], path: &[&[u8; 4]]) -> Option<&'a [u8]> {
    path.iter().try_fold(b, |b, kind| {
        boxes(b)
            .into_iter()
            .find(|(k, _)| k == &kind.as_slice())
            .map(|(_, body)| body)
    })
}

#[derive(Default, Clone, Copy)]
struct Defaults {
    duration: u32,
    size: u32,
    flags: u32,
}

/// A sample still in the file.
struct Pending {
    track: usize,
    at: u64,
    size: u32,
    dts: i64,
    cts: i64,
    duration: u32,
    sync: bool,
}

pub(crate) struct Fmp4Source {
    r: BufReader<File>,
    /// Where `r` stands, so nearby seeks keep its buffer.
    pos: u64,
    len: u64,
    /// The next top-level box.
    next_box: u64,
    want: Want,
    tracks: Vec<Track>,
    /// Track ids of the init segment in force; `None` for a track not taken.
    ids: HashMap<u32, (Option<usize>, Defaults)>,
    /// Decode time each track has reached, for fragments that don't state theirs.
    reached: Vec<i64>,
    pending: VecDeque<Pending>,
}

impl Fmp4Source {
    pub fn open(path: &Path, want: Want) -> Result<Self> {
        let file = File::open(path)?;
        let len = file.metadata()?.len();
        Ok(Self {
            r: BufReader::with_capacity(256 * 1024, file),
            pos: 0,
            len,
            next_box: 0,
            want,
            tracks: vec![],
            ids: HashMap::new(),
            reached: vec![],
            pending: VecDeque::new(),
        })
    }

    fn read_at(&mut self, at: u64, buf: &mut [u8]) -> Result<()> {
        if at != self.pos {
            match i64::try_from(at as i128 - self.pos as i128) {
                Ok(by) => self.r.seek_relative(by)?,
                Err(_) => {
                    self.r.seek(SeekFrom::Start(at))?;
                }
            }
        }
        self.r.read_exact(buf)?;
        self.pos = at + buf.len() as u64;
        Ok(())
    }

    /// Read one top-level box; false at the end of the file.
    fn advance(&mut self) -> Result<bool> {
        let at = self.next_box;
        if at + 8 > self.len {
            return Ok(false);
        }
        let mut head = [0; 8];
        self.read_at(at, &mut head)?;
        let mut size = u32::from_be_bytes([head[0], head[1], head[2], head[3]]) as u64;
        let mut header = 8;
        if size == 1 {
            let mut large = [0; 8];
            self.read_at(at + 8, &mut large)?;
            size = u64::from_be_bytes(large);
            header = 16;
        } else if size == 0 {
            size = self.len - at;
        }
        if size < header || size > self.len - at {
            return Err(broken());
        }
        self.next_box = at + size;
        let kind = &head[4..8];
        if kind == b"moov" || kind == b"moof" {
            if size > MAX_INDEX {
                return Err(broken());
            }
            let mut body = vec![0; (size - header) as usize];
            self.read_at(at + header, &mut body)?;
            if kind == b"moov" {
                self.read_moov(&body)?;
            } else {
                self.read_moof(&body, at)?;
            }
        }
        Ok(true)
    }

    fn read_moov(&mut self, moov: &[u8]) -> Result<()> {
        let mut defaults = HashMap::new();
        if let Some(mvex) = find(moov, &[b"mvex"]) {
            for (_, body) in boxes(mvex).into_iter().filter(|(k, _)| *k == b"trex") {
                let mut f = Fields(body);
                f.head()?;
                let id = f.u32()?;
                f.u32()?; // sample description
                let d = Defaults {
                    duration: f.u32()?,
                    size: f.u32()?,
                    flags: f.u32()?,
                };
                defaults.insert(id, d);
            }
        }
        self.ids.clear();
        let mut seen = [0usize; 2];
        for (_, trak) in boxes(moov).into_iter().filter(|(k, _)| *k == b"trak") {
            let mut tkhd = Fields(find(trak, &[b"tkhd"]).ok_or_else(broken)?);
            let (version, _) = tkhd.head()?;
            tkhd.take(if version == 1 { 16 } else { 8 })?;
            let id = tkhd.u32()?;
            let taken = self.read_trak(trak, tkhd.0, version)?;
            let index = match taken {
                None => None,
                Some(t) => {
                    let nth = seen[t.media as usize];
                    seen[t.media as usize] += 1;
                    Some(self.adopt(t, nth)?)
                }
            };
            let d = defaults.get(&id).copied().unwrap_or_default();
            self.ids.insert(id, (index, d));
        }
        Ok(())
    }

    /// `None` for a track that isn't wanted, or is neither video nor sound.
    fn read_trak(&self, trak: &[u8], tkhd: &[u8], version: u8) -> Result<Option<Track>> {
        let mdia = find(trak, &[b"mdia"]).ok_or_else(broken)?;
        let hdlr = find(mdia, &[b"hdlr"]).ok_or_else(broken)?;
        let media = match hdlr.get(8..12) {
            Some(b"vide") if self.want.video => Media::Video,
            Some(b"soun") if self.want.audio => Media::Audio,
            _ => return Ok(None),
        };
        let mut mdhd = Fields(find(mdia, &[b"mdhd"]).ok_or_else(broken)?);
        let (v, _) = mdhd.head()?;
        mdhd.take(if v == 1 { 16 } else { 8 })?;
        let timescale = mdhd.u32()?;
        if timescale == 0 {
            return Err(broken());
        }

        let mut stsd = Fields(find(mdia, &[b"minf", b"stbl", b"stsd"]).ok_or_else(broken)?);
        stsd.head()?;
        if stsd.u32()? != 1 {
            return unsupported("a track with several formats");
        }
        let entry = stsd.0.to_vec();
        match entry.get(4..8) {
            None => return Err(broken()),
            Some(b"encv" | b"enca") => return unsupported("the stream is encrypted"),
            _ => {}
        }

        let mut edit = 0;
        if let Some(b) = find(trak, &[b"edts", b"elst"]) {
            let mut f = Fields(b);
            let (v, _) = f.head()?;
            for _ in 0..f.u32()? {
                f.sized(v)?;
                let start = if v == 1 {
                    f.u64()? as i64
                } else {
                    f.u32()? as i32 as i64
                };
                f.u32()?; // rate
                if start >= 0 {
                    edit = start;
                    break;
                }
            }
        }
        // the rest of tkhd: reserved, duration, reserved, layer to matrix, size
        let mut f = Fields(tkhd);
        f.take(4 + if version == 1 { 8 } else { 4 } + 8 + 8 + 36)?;
        Ok(Some(Track {
            media,
            timescale,
            entry,
            width: f.u32()?,
            height: f.u32()?,
            edit,
            timed: true,
            steady: false,
        }))
    }

    /// Match a track of a new init segment to the one it carries on, or add it.
    fn adopt(&mut self, t: Track, nth: usize) -> Result<usize> {
        let known = (0..self.tracks.len())
            .filter(|&i| self.tracks[i].media == t.media)
            .nth(nth);
        match known {
            None => {
                self.tracks.push(t);
                self.reached.push(0);
                Ok(self.tracks.len() - 1)
            }
            Some(i)
                if self.tracks[i].entry == t.entry && self.tracks[i].timescale == t.timescale =>
            {
                Ok(i)
            }
            Some(_) => unsupported("the stream's format changes partway"),
        }
    }

    fn read_moof(&mut self, moof: &[u8], at: u64) -> Result<()> {
        // where the next run starts when it doesn't say
        let mut cursor = at;
        for (_, traf) in boxes(moof).into_iter().filter(|(k, _)| *k == b"traf") {
            let mut f = Fields(find(traf, &[b"tfhd"]).ok_or_else(broken)?);
            let (_, flags) = f.head()?;
            let id = f.u32()?;
            let &(index, mut d) = self.ids.get(&id).ok_or_else(broken)?;
            // an explicit base counts from the start of the segment's own file,
            // not of this one; there it is the position of the moof
            let explicit = flags & 1 != 0;
            if explicit {
                f.u64()?;
            }
            let base = if explicit || flags & 0x2_0000 != 0 {
                at
            } else {
                cursor
            };
            cursor = base;
            if flags & 2 != 0 {
                f.u32()?;
            }
            if flags & 8 != 0 {
                d.duration = f.u32()?;
            }
            if flags & 0x10 != 0 {
                d.size = f.u32()?;
            }
            if flags & 0x20 != 0 {
                d.flags = f.u32()?;
            }
            let mut dts = match (find(traf, &[b"tfdt"]), index) {
                (Some(b), _) => {
                    let mut f = Fields(b);
                    let (v, _) = f.head()?;
                    f.sized(v)? as i64
                }
                (None, Some(i)) => self.reached[i],
                (None, None) => 0,
            };
            for (_, body) in boxes(traf).into_iter().filter(|(k, _)| *k == b"trun") {
                let mut f = Fields(body);
                let (_, flags) = f.head()?;
                let count = f.u32()?;
                if flags & 1 != 0 {
                    cursor = base.saturating_add_signed(f.u32()? as i32 as i64);
                }
                let first = if flags & 4 != 0 { Some(f.u32()?) } else { None };
                for n in 0..count {
                    let mut field = |bit: u32, or: u32| {
                        if flags & bit != 0 {
                            f.u32()
                        } else {
                            Ok(or)
                        }
                    };
                    let duration = field(0x100, d.duration)?;
                    let size = field(0x200, d.size)?;
                    let sample_flags = field(0x400, d.flags)?;
                    let cts = field(0x800, 0)? as i32 as i64;
                    let sample_flags = first.filter(|_| n == 0).unwrap_or(sample_flags);
                    if cursor + size as u64 > self.len {
                        return Err(broken());
                    }
                    if let Some(track) = index {
                        self.pending.push_back(Pending {
                            track,
                            at: cursor,
                            size,
                            dts,
                            cts,
                            duration,
                            sync: sample_flags & 0x1_0000 == 0,
                        });
                    }
                    cursor += size as u64;
                    dts += duration as i64;
                }
            }
            if let Some(i) = index {
                self.reached[i] = dts;
            }
        }
        Ok(())
    }
}

impl Source for Fmp4Source {
    fn next(&mut self) -> Result<Option<Sample>> {
        while self.pending.is_empty() {
            if !self.advance()? {
                return Ok(None);
            }
        }
        let Some(p) = self.pending.pop_front() else {
            return Ok(None);
        };
        let mut data = vec![0; p.size as usize];
        self.read_at(p.at, &mut data)?;
        Ok(Some(Sample {
            track: p.track,
            dts: p.dts,
            cts: p.cts,
            duration: p.duration,
            sync: p.sync,
            data,
        }))
    }

    fn track(&self, index: usize) -> &Track {
        &self.tracks[index]
    }
}
