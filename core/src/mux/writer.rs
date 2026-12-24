//! Writes one MP4: the samples in `mdat` as they come, then the index (`moov`).

use std::fs::File;
use std::io::{BufWriter, Seek, SeekFrom, Write};
use std::path::Path;

use super::{put_box, unsupported, Media, Result, Sample, Track, CLOCK};

/// Movie timescale: `tkhd` durations and empty edits are in milliseconds.
const MOVIE_SCALE: i64 = 1000;
/// Timestamps that jump ahead by more than this, or back by more than
/// [`MAX_BACK`], restarted (an ad, a spliced stream) rather than left a gap.
const MAX_AHEAD: i64 = 10 * CLOCK;
/// The same when a track beside it in the stream hasn't got that far either.
const MAX_AHEAD_TOGETHER: i64 = CLOCK;
const MAX_BACK: i64 = CLOCK;
/// Samples in a row kept as one chunk.
const CHUNK_SAMPLES: u32 = 128;
/// Samples looked at for the first one shown, past any reordering.
const REORDER: usize = 64;

fn rescale(v: i64, from: i64, to: i64) -> i64 {
    (v as i128 * to as i128).div_euclid(from as i128) as i64
}

struct Chunk {
    at: u64,
    samples: u32,
}

struct Out {
    source: usize,
    track: usize,
    media: Media,
    scale: i64,
    /// Which of `Writer::epochs` its timestamps are in.
    epoch: usize,
    sizes: Vec<u32>,
    dts: Vec<i64>,
    cts: Vec<i32>,
    /// 1-based numbers of the samples playback can start from.
    sync: Vec<u32>,
    chunks: Vec<Chunk>,
    /// Decode time the next sample is due at.
    due: i64,
    /// How long the last sample lasts.
    step: i64,
    /// Leaving out sound that repeats what is already there.
    repeats: bool,
}

impl Out {
    fn first_shown(&self) -> i64 {
        (0..self.dts.len().min(REORDER))
            .map(|i| self.dts[i] + self.cts[i] as i64)
            .min()
            .unwrap_or(0)
    }

    /// When the last sample shown ends, which reordering puts after `due`.
    fn last_shown(&self) -> i64 {
        (self.dts.len().saturating_sub(REORDER)..self.dts.len())
            .map(|i| self.dts[i] + self.cts[i] as i64 + self.step)
            .max()
            .unwrap_or(0)
    }
}

pub(crate) struct Writer {
    file: BufWriter<File>,
    /// Where the `mdat` box begins.
    mdat: u64,
    pos: u64,
    outs: Vec<Out>,
    /// What to add to timestamps (90 kHz) after each restart, so the tracks
    /// carry on together.
    epochs: Vec<i64>,
    /// The track the last sample went to.
    last: Option<usize>,
}

impl Writer {
    pub fn create(path: &Path) -> Result<Self> {
        let mut head = Vec::new();
        put_box(&mut head, b"ftyp", |b| {
            b.extend_from_slice(b"isom");
            b.extend_from_slice(&0x200u32.to_be_bytes());
            b.extend_from_slice(b"isomiso2mp41");
        });
        let mdat = head.len() as u64;
        // 64-bit size, filled in at the end
        head.extend_from_slice(&1u32.to_be_bytes());
        head.extend_from_slice(b"mdat");
        head.extend_from_slice(&[0; 8]);
        let mut file = BufWriter::with_capacity(1024 * 1024, File::create(path)?);
        file.write_all(&head)?;
        Ok(Self {
            file,
            mdat,
            pos: head.len() as u64,
            outs: vec![],
            epochs: vec![0],
            last: None,
        })
    }

    pub fn has(&self, source: usize) -> bool {
        self.outs.iter().any(|o| o.source == source)
    }

    /// Add a sample. Returns the time its track has reached (90 kHz).
    pub fn push(&mut self, source: usize, track: &Track, s: &Sample) -> Result<i64> {
        let scale = track.timescale as i64;
        let index = match self
            .outs
            .iter()
            .position(|o| o.source == source && o.track == s.track)
        {
            Some(i) => i,
            None => {
                self.outs.push(Out {
                    source,
                    track: s.track,
                    media: track.media,
                    scale,
                    epoch: self.epochs.len() - 1,
                    sizes: vec![],
                    dts: vec![],
                    cts: vec![],
                    sync: vec![],
                    chunks: vec![],
                    due: 0,
                    step: scale / 30,
                    repeats: false,
                });
                self.outs.len() - 1
            }
        };
        let raw = rescale(s.dts, scale, CLOCK);
        // how far the tracks beside it have got
        let beside = (self.outs.iter().enumerate())
            .filter(|&(i, o)| i != index && o.source == source)
            .map(|(_, o)| rescale(o.due, o.scale, CLOCK))
            .max();
        let o = &mut self.outs[index];
        if !o.dts.is_empty() {
            let due = rescale(o.due, scale, CLOCK);
            let fits = |shift: i64| {
                let at = raw + shift;
                let ahead = match beside {
                    Some(b) if b + MAX_AHEAD_TOGETHER < at => MAX_AHEAD_TOGETHER,
                    _ => MAX_AHEAD,
                };
                (-MAX_BACK..=ahead).contains(&(at - due))
            };
            if !fits(self.epochs[o.epoch]) {
                // another track may have met this restart already
                let known = (o.epoch + 1..self.epochs.len()).find(|&e| fits(self.epochs[e]));
                o.epoch = known.unwrap_or_else(|| {
                    self.epochs.push(due - raw);
                    self.epochs.len() - 1
                });
            }
        }
        let meant = s.dts + rescale(self.epochs[o.epoch], CLOCK, scale);
        let mut dts = meant;
        if let Some(&prev) = o.dts.last() {
            if track.steady {
                let length = s.duration as i64;
                // once leaving repeats out, go on until the two line up
                let slack = if o.repeats { length / 2 } else { 2 * length };
                o.repeats = meant < o.due - slack;
                if o.repeats {
                    return Ok(rescale(o.due, scale, CLOCK));
                }
                if meant <= o.due + 2 * length {
                    dts = o.due;
                }
            }
            dts = dts.max(prev + 1);
        }
        o.step = match (s.duration, o.dts.last()) {
            // a gap is not the pace of what follows it
            (0, Some(prev)) if dts - prev <= scale => dts - prev,
            (0, _) => o.step,
            (d, _) => d as i64,
        };
        o.due = dts + o.step;

        let extends =
            self.last == Some(index) && o.chunks.last().is_some_and(|c| c.samples < CHUNK_SAMPLES);
        if extends {
            if let Some(c) = o.chunks.last_mut() {
                c.samples += 1;
            }
        } else {
            o.chunks.push(Chunk {
                at: self.pos,
                samples: 1,
            });
        }
        self.last = Some(index);
        o.sizes.push(s.data.len() as u32);
        o.dts.push(dts);
        // a clamped sample is still shown when it was meant to be
        let moved = if track.steady { 0 } else { meant - dts };
        o.cts.push((s.cts + moved) as i32);
        if s.sync {
            o.sync.push(o.sizes.len() as u32);
        }
        self.file.write_all(&s.data)?;
        self.pos += s.data.len() as u64;
        Ok(rescale(o.due, scale, CLOCK))
    }

    /// Write the index. `track` gives a source's track, now fully described.
    pub fn finish<'a>(mut self, track: impl Fn(usize, usize) -> &'a Track) -> Result<()> {
        if self.outs.is_empty() {
            return unsupported("no video or sound found");
        }
        self.outs.sort_by_key(|o| o.media as u8);

        // when each track starts, on the shared clock
        let starts: Vec<(i64, Option<i64>)> = self
            .outs
            .iter()
            .map(|o| {
                let t = track(o.source, o.track);
                let shown = o.first_shown().max(t.edit);
                let at = t.timed.then(|| rescale(shown - t.edit, o.scale, CLOCK));
                (shown, at)
            })
            .collect();
        let origin = starts.iter().filter_map(|s| s.1).min().unwrap_or(0);

        let mut traks = Vec::new();
        let mut longest = 0;
        let mut sounds = 0;
        for (n, (o, &(shown, at))) in self.outs.iter().zip(&starts).enumerate() {
            let wait = rescale(at.map_or(0, |a| a - origin), CLOCK, MOVIE_SCALE);
            let first = o.dts[0];
            let plays = -rescale((shown - o.last_shown()).min(0), o.scale, MOVIE_SCALE);
            longest = longest.max(wait + plays);
            // only the first sound track plays by default
            let enabled = o.media == Media::Video || sounds == 0;
            sounds += (o.media == Media::Audio) as u32;
            put_trak(
                &mut traks,
                o,
                track(o.source, o.track),
                Timing {
                    id: n as u32 + 1,
                    enabled,
                    wait,
                    plays,
                    skip: shown - first,
                },
            );
        }

        let mut moov = Vec::new();
        put_box(&mut moov, b"moov", |b| {
            put_box(b, b"mvhd", |b| {
                put_times(b, 0, MOVIE_SCALE as u32, longest);
                b.extend_from_slice(&0x0001_0000u32.to_be_bytes()); // rate
                b.extend_from_slice(&0x0100u16.to_be_bytes()); // volume
                b.extend_from_slice(&[0; 10]);
                put_matrix(b);
                b.extend_from_slice(&[0; 24]);
                b.extend_from_slice(&(self.outs.len() as u32 + 1).to_be_bytes());
            });
            b.extend_from_slice(&traks);
        });
        self.file.write_all(&moov)?;
        self.file.seek(SeekFrom::Start(self.mdat + 8))?;
        self.file.write_all(&(self.pos - self.mdat).to_be_bytes())?;
        self.file.flush()?;
        Ok(())
    }
}

struct Timing {
    id: u32,
    enabled: bool,
    /// Movie time before the track starts.
    wait: i64,
    /// Movie time it plays for.
    plays: i64,
    /// Media time to start from.
    skip: i64,
}

/// Version, flags, creation and modification times, timescale and duration.
fn put_times(b: &mut Vec<u8>, flags: u32, scale: u32, duration: i64) {
    match u32::try_from(duration) {
        Ok(d) => {
            b.extend_from_slice(&flags.to_be_bytes());
            b.extend_from_slice(&[0; 8]);
            b.extend_from_slice(&scale.to_be_bytes());
            b.extend_from_slice(&d.to_be_bytes());
        }
        Err(_) => {
            b.extend_from_slice(&(1 << 24 | flags).to_be_bytes());
            b.extend_from_slice(&[0; 16]);
            b.extend_from_slice(&scale.to_be_bytes());
            b.extend_from_slice(&duration.to_be_bytes());
        }
    }
}

fn put_matrix(b: &mut Vec<u8>) {
    for v in [0x0001_0000u32, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000] {
        b.extend_from_slice(&v.to_be_bytes());
    }
}

/// A full box (version 0, no flags) holding a counted table.
fn put_table(b: &mut Vec<u8>, kind: &[u8; 4], version: u8, rows: &[u32], per_row: usize) {
    put_box(b, kind, |b| {
        b.extend_from_slice(&[version, 0, 0, 0]);
        b.extend_from_slice(&((rows.len() / per_row) as u32).to_be_bytes());
        for r in rows {
            b.extend_from_slice(&r.to_be_bytes());
        }
    });
}

/// `(run length, value)` pairs.
fn runs(values: impl Iterator<Item = u32>) -> Vec<u32> {
    let mut out: Vec<u32> = Vec::new();
    for v in values {
        match out.as_mut_slice() {
            [.., n, last] if *last == v => *n += 1,
            _ => out.extend([1, v]),
        }
    }
    out
}

fn put_trak(out: &mut Vec<u8>, o: &Out, t: &Track, time: Timing) {
    let media_length = o.due - o.dts[0];
    put_box(out, b"trak", |b| {
        put_box(b, b"tkhd", |b| {
            // in the movie, and enabled
            b.extend_from_slice(&(2 | time.enabled as u32).to_be_bytes());
            b.extend_from_slice(&[0; 8]);
            b.extend_from_slice(&time.id.to_be_bytes());
            b.extend_from_slice(&[0; 4]);
            b.extend_from_slice(&((time.wait + time.plays) as u32).to_be_bytes());
            b.extend_from_slice(&[0; 10]);
            let sound = o.media == Media::Audio;
            b.extend_from_slice(&(sound as u16).to_be_bytes()); // alternate group
            b.extend_from_slice(&(if sound { 0x0100u16 } else { 0 }).to_be_bytes());
            b.extend_from_slice(&[0; 2]);
            put_matrix(b);
            b.extend_from_slice(&t.width.to_be_bytes());
            b.extend_from_slice(&t.height.to_be_bytes());
        });
        if time.wait > 0 || time.skip > 0 {
            let mut rows = Vec::new();
            const NORMAL_RATE: u32 = 0x0001_0000;
            if time.wait > 0 {
                rows.extend([time.wait as u32, u32::MAX, NORMAL_RATE]);
            }
            rows.extend([time.plays as u32, time.skip as u32, NORMAL_RATE]);
            put_box(b, b"edts", |b| put_table(b, b"elst", 0, &rows, 3));
        }
        put_box(b, b"mdia", |b| {
            put_box(b, b"mdhd", |b| {
                put_times(b, 0, t.timescale, media_length);
                b.extend_from_slice(&[0x55, 0xc4, 0, 0]); // language: undetermined
            });
            put_box(b, b"hdlr", |b| {
                b.extend_from_slice(&[0; 8]);
                b.extend_from_slice(match o.media {
                    Media::Video => b"vide",
                    Media::Audio => b"soun",
                });
                b.extend_from_slice(&[0; 13]);
            });
            put_box(b, b"minf", |b| {
                match o.media {
                    Media::Video => put_box(b, b"vmhd", |b| {
                        b.extend_from_slice(&[0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0]);
                    }),
                    Media::Audio => put_box(b, b"smhd", |b| b.extend_from_slice(&[0; 8])),
                }
                put_box(b, b"dinf", |b| {
                    put_box(b, b"dref", |b| {
                        b.extend_from_slice(&[0, 0, 0, 0, 0, 0, 0, 1]);
                        // the data is in this file
                        put_box(b, b"url ", |b| b.extend_from_slice(&[0, 0, 0, 1]));
                    });
                });
                put_box(b, b"stbl", |b| put_tables(b, o, t));
            });
        });
    });
}

fn put_tables(b: &mut Vec<u8>, o: &Out, t: &Track) {
    put_box(b, b"stsd", |b| {
        b.extend_from_slice(&[0, 0, 0, 0, 0, 0, 0, 1]);
        b.extend_from_slice(&t.entry);
    });
    let ends = o.dts.iter().skip(1).copied().chain([o.due]);
    let steps = runs(o.dts.iter().zip(ends).map(|(a, z)| (z - a) as u32));
    put_table(b, b"stts", 0, &steps, 2);
    if o.cts.iter().any(|&c| c != 0) {
        let signed = o.cts.iter().any(|&c| c < 0);
        let offsets = runs(o.cts.iter().map(|&c| c as u32));
        put_table(b, b"ctts", signed as u8, &offsets, 2);
    }
    if o.media == Media::Video && o.sync.len() < o.sizes.len() {
        put_table(b, b"stss", 0, &o.sync, 1);
    }
    let mut to_chunk: Vec<u32> = Vec::new();
    for (i, c) in o.chunks.iter().enumerate() {
        if to_chunk.len() < 3 || to_chunk[to_chunk.len() - 2] != c.samples {
            to_chunk.extend([i as u32 + 1, c.samples, 1]);
        }
    }
    put_table(b, b"stsc", 0, &to_chunk, 3);
    put_box(b, b"stsz", |b| {
        b.extend_from_slice(&[0; 8]);
        b.extend_from_slice(&(o.sizes.len() as u32).to_be_bytes());
        for s in &o.sizes {
            b.extend_from_slice(&s.to_be_bytes());
        }
    });
    if o.chunks.last().is_some_and(|c| c.at > u32::MAX as u64) {
        let rows: Vec<u32> = o
            .chunks
            .iter()
            .flat_map(|c| [(c.at >> 32) as u32, c.at as u32])
            .collect();
        put_table(b, b"co64", 0, &rows, 2);
    } else {
        let rows: Vec<u32> = o.chunks.iter().map(|c| c.at as u32).collect();
        put_table(b, b"stco", 0, &rows, 1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn track(media: Media, timescale: u32) -> Track {
        Track {
            media,
            timescale,
            entry: vec![],
            width: 0,
            height: 0,
            edit: 0,
            timed: true,
            steady: media == Media::Audio,
        }
    }

    fn sample(track: usize, dts: i64, duration: u32) -> Sample {
        Sample {
            track,
            dts,
            cts: 0,
            duration,
            sync: true,
            data: vec![0],
        }
    }

    /// Push each time (in seconds) as a 0.1 s sample of both tracks; what the
    /// video's decode times came to, in tenths.
    fn times(name: &str, at: &[f64]) -> (Vec<i64>, Vec<i64>) {
        let path = std::env::temp_dir().join(format!("shinsoku_writer_{name}"));
        let mut w = Writer::create(&path).unwrap();
        let (v, a) = (track(Media::Video, 90_000), track(Media::Audio, 1000));
        for t in at {
            let s = sample(0, (t * 90_000.0).round() as i64, 0);
            w.push(0, &v, &s).unwrap();
            let s = sample(1, (t * 1000.0).round() as i64, 100);
            w.push(0, &a, &s).unwrap();
        }
        let _ = std::fs::remove_file(&path);
        let tenths = |o: &Out| o.dts.iter().map(|d| d * 10 / o.scale).collect();
        (tenths(&w.outs[0]), tenths(&w.outs[1]))
    }

    #[test]
    fn a_splice_carries_on_where_the_stream_was() {
        // an ad on its own clock, then back to the show
        let at = [8.0, 8.1, 8.2, 0.0, 0.1, 0.2, 8.3, 8.4, 500.0, 500.1];
        let (video, audio) = times("splice", &at);
        assert_eq!(video, (80..90).collect::<Vec<_>>());
        assert_eq!(audio, video);
    }

    #[test]
    fn a_short_gap_stays() {
        let (video, audio) = times("gap", &[1.0, 1.1, 1.8, 1.9]);
        assert_eq!(video, [10, 11, 18, 19]);
        assert_eq!(audio, video);
    }

    #[test]
    fn repeated_sound_is_dropped() {
        let (_, audio) = times("overlap", &[1.0, 1.1, 1.2, 1.3, 1.0, 1.1, 1.2, 1.3, 1.4]);
        assert_eq!(audio.last(), Some(&14));
        assert!(audio.windows(2).all(|w| w[1] == w[0] + 1), "{audio:?}");
    }
}
