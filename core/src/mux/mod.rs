//! Repackages a downloaded HLS stream as one plain MP4, without re-encoding:
//! H.264 and AAC out of MPEG-TS, AAC out of packed audio (ADTS), and any codec
//! out of fragmented MP4. A separate audio stream is joined to the video.
//!
//! Samples are copied as they are read, so memory holds only the sample tables.

mod adts;
mod avc;
mod fmp4;
mod reader;
mod ts;
mod writer;

use std::fs::File;
use std::io;
use std::path::Path;

use reader::Reader;
use writer::Writer;

#[derive(Debug, thiserror::Error)]
pub enum MuxError {
    /// The stream holds something that can't go in the file; trying again won't help.
    #[error("{0}")]
    Unsupported(String),
    #[error(transparent)]
    Io(#[from] io::Error),
    #[error("cancelled")]
    Cancelled,
}

pub(crate) type Result<T> = std::result::Result<T, MuxError>;

pub(crate) fn unsupported<T>(why: impl Into<String>) -> Result<T> {
    Err(MuxError::Unsupported(why.into()))
}

/// Ticks per second of MPEG-TS timestamps, and the clock sources are aligned on.
pub(crate) const CLOCK: i64 = 90_000;

#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) enum Media {
    Video,
    Audio,
}

/// Which tracks to take from a source.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Want {
    pub video: bool,
    pub audio: bool,
}

#[derive(Debug, Clone)]
pub(crate) struct Track {
    pub media: Media,
    pub timescale: u32,
    /// The sample entry box (`avc1`, `mp4a`, …) for `stsd`.
    pub entry: Vec<u8>,
    /// 16.16 fixed point, as `tkhd` stores them; 0 for audio.
    pub width: u32,
    pub height: u32,
    /// Media time presentation starts at (an edit list), in `timescale`.
    pub edit: i64,
    /// Timestamps share the other tracks' clock. False for packed audio that
    /// carries none, which then starts with the video.
    pub timed: bool,
    /// Every sample lasts as long, so small timestamp errors are rounding and
    /// larger overlaps are repeated sound.
    pub steady: bool,
}

pub(crate) struct Sample {
    pub track: usize,
    pub dts: i64,
    /// Presentation time minus `dts`.
    pub cts: i64,
    /// 0 when the source doesn't say.
    pub duration: u32,
    pub sync: bool,
    pub data: Vec<u8>,
}

pub(crate) trait Source {
    /// The next sample in file order; `None` at the end.
    fn next(&mut self) -> Result<Option<Sample>>;
    /// Complete for a track once it has given a sample.
    fn track(&self, index: usize) -> &Track;
}

fn open(path: &Path, want: Want) -> Result<Box<dyn Source>> {
    let mut r = Reader::new(File::open(path)?);
    let head = r.peek(16)?;
    if fmp4::looks_like(head) {
        Ok(Box::new(fmp4::Fmp4Source::open(path, want)?))
    } else if adts::looks_like(head) {
        Ok(Box::new(adts::PackedSource::new(r)))
    } else {
        Ok(Box::new(ts::TsSource::new(r, want)))
    }
}

/// The file extension for what `path` holds: `mp4`, `aac`, or `ts` for the rest.
pub fn extension_of(path: &Path) -> &'static str {
    let head = File::open(path).and_then(|f| Reader::new(f).peek(16).map(<[u8]>::to_vec));
    match head {
        Ok(h) if fmp4::looks_like(&h) => "mp4",
        Ok(h) if adts::looks_like(&h) => "aac",
        _ => "ts",
    }
}

/// Write `video` as an MP4 at `out`, with `audio`'s sound in place of its own
/// when given. `cancelled` is asked between samples. On an error `out` may be
/// left half written.
pub fn to_mp4(
    video: &Path,
    audio: Option<&Path>,
    out: &Path,
    cancelled: impl Fn() -> bool,
) -> Result<()> {
    let mut sources = vec![open(
        video,
        Want {
            video: true,
            audio: audio.is_none(),
        },
    )?];
    if let Some(audio) = audio {
        sources.push(open(
            audio,
            Want {
                video: false,
                audio: true,
            },
        )?);
    }

    let mut writer = Writer::create(out)?;
    // how far each source has got; the one behind goes next, which interleaves them
    let mut reached: Vec<Option<i64>> = vec![Some(i64::MIN); sources.len()];
    while let Some((i, _)) = reached
        .iter()
        .enumerate()
        .filter_map(|(i, t)| t.map(|t| (i, t)))
        .min_by_key(|&(_, t)| t)
    {
        if cancelled() {
            return Err(MuxError::Cancelled);
        }
        reached[i] = match sources[i].next()? {
            Some(s) => {
                let at = writer.push(i, sources[i].track(s.track), &s)?;
                Some(at)
            }
            None => None,
        };
    }
    if audio.is_some() && !(writer.has(0) && writer.has(1)) {
        return unsupported("the stream's video or sound is empty");
    }
    writer.finish(|source, track| sources[source].track(track))
}

/// A box: size, type, then whatever `body` appends.
pub(crate) fn put_box(out: &mut Vec<u8>, kind: &[u8; 4], body: impl FnOnce(&mut Vec<u8>)) {
    let start = out.len();
    out.extend_from_slice(&[0; 4]);
    out.extend_from_slice(kind);
    body(out);
    let size = (out.len() - start) as u32;
    out[start..start + 4].copy_from_slice(&size.to_be_bytes());
}
