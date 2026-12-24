//! Minimal HLS (M3U8) playlist parser + AES-128 segment decryption. Covers the
//! VOD subset Shinsoku downloads: master variant selection with its separate
//! audio (`#EXT-X-MEDIA`), media segment lists and byte ranges, `#EXT-X-KEY`
//! (AES-128 / NONE / SAMPLE-AES), `#EXT-X-MAP` (fMP4 init), and `#EXT-X-ENDLIST`. Live playlists (no ENDLIST) and SAMPLE-AES are handled by
//! the caller. The format is line-based, so a hand-rolled parser avoids a dep;
//! `url::Url::join` resolves relative/scheme-relative/absolute segment URIs.

use anyhow::{anyhow, Result};
use url::Url;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum KeyMethod {
    None,
    Aes128,
    SampleAes,
}

#[derive(Debug, Clone)]
pub struct KeyInfo {
    pub method: KeyMethod,
    /// Key location; `None` for `METHOD=NONE`.
    pub uri: Option<Url>,
    /// Explicit IV if the tag carried one; otherwise derive from the sequence number.
    pub iv: Option<[u8; 16]>,
}

/// A slice of a resource (`#EXT-X-BYTERANGE`).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ByteRange {
    pub start: u64,
    pub len: u64,
}

/// `#EXT-X-MAP`: the fMP4 init segment that the segments after it need.
#[derive(Debug, Clone)]
pub struct InitSegment {
    pub url: Url,
    pub range: Option<ByteRange>,
    pub key: Option<KeyInfo>,
}

#[derive(Debug, Clone)]
pub struct MediaSegment {
    pub url: Url,
    pub range: Option<ByteRange>,
    /// Index into [`MediaPlaylist::inits`].
    pub init: Option<usize>,
    /// Encryption in force for this segment; `None` when unencrypted.
    pub key: Option<KeyInfo>,
    /// Media sequence number (for sequence-derived IVs).
    pub seq: u64,
}

#[derive(Debug, Clone)]
pub struct MediaPlaylist {
    pub segments: Vec<MediaSegment>,
    /// `#EXT-X-MAP` init segments, in order; empty unless the stream is fMP4.
    pub inits: Vec<InitSegment>,
    /// `#EXT-X-ENDLIST` seen → VOD (finite). False ⇒ live, which we refuse.
    pub endlist: bool,
}

#[derive(Debug, Clone)]
pub struct Variant {
    pub url: Url,
    pub bandwidth: u64,
    pub resolution: Option<String>,
    pub codecs: Option<String>,
    /// `AUDIO` group its sound comes from, when that may be a separate stream.
    pub audio_group: Option<String>,
}

/// `#EXT-X-MEDIA:TYPE=AUDIO`: one choice of sound for the variants of its group.
#[derive(Debug, Clone)]
pub struct AudioRendition {
    pub group: String,
    /// `None` when the sound is in the variant itself.
    pub url: Option<Url>,
    pub default: bool,
    pub autoselect: bool,
}

#[derive(Debug, Clone)]
pub struct MasterPlaylist {
    pub variants: Vec<Variant>,
    pub audio: Vec<AudioRendition>,
}

#[derive(Debug, Clone)]
pub enum Playlist {
    Master(MasterPlaylist),
    Media(MediaPlaylist),
}

/// Whether `url` names an HLS playlist (`.m3u8`, before any query or fragment).
pub fn is_playlist_url(url: &str) -> bool {
    url.split(['?', '#'])
        .next()
        .unwrap_or(url)
        .to_ascii_lowercase()
        .ends_with(".m3u8")
}

/// Parse a playlist, resolving URIs against `base` (the playlist's own URL).
pub fn parse(text: &str, base: &Url) -> Result<Playlist> {
    if !text.contains("#EXTM3U") {
        return Err(anyhow!("not an M3U8 playlist"));
    }
    if text.contains("#EXT-X-STREAM-INF") {
        Ok(Playlist::Master(parse_master(text, base)))
    } else {
        Ok(Playlist::Media(parse_media(text, base)?))
    }
}

/// Highest-bitrate variant.
pub fn pick_best(variants: &[Variant]) -> Option<&Variant> {
    variants.iter().max_by_key(|v| v.bandwidth)
}

impl MasterPlaylist {
    /// The variant to download, with the address of its sound when that is a
    /// stream of its own. Among copies of the best picture that differ only in
    /// their separate sound, AAC wins over Dolby, which many players can't play.
    pub fn pick(&self) -> Option<(&Variant, Option<&Url>)> {
        let best = pick_best(&self.variants)?;
        let dolby = |v: &Variant| {
            let codecs = v.codecs.as_deref().unwrap_or_default();
            codecs.contains("ac-3") || codecs.contains("ec-3")
        };
        let best = if dolby(best) && self.audio_of(best).is_some() {
            self.variants
                .iter()
                .filter(|v| v.resolution == best.resolution && !dolby(v))
                .filter(|v| self.audio_of(v).is_some())
                .max_by_key(|v| v.bandwidth)
                .unwrap_or(best)
        } else {
            best
        };
        Some((best, self.audio_of(best)))
    }

    fn audio_of(&self, v: &Variant) -> Option<&Url> {
        let group = v.audio_group.as_deref()?;
        let choices = || self.audio.iter().filter(|a| a.group == group);
        choices()
            .find(|a| a.default)
            .or_else(|| choices().find(|a| a.autoselect))
            .or_else(|| choices().next())?
            .url
            .as_ref()
    }
}

fn parse_master(text: &str, base: &Url) -> MasterPlaylist {
    let mut variants = Vec::new();
    let mut audio = Vec::new();
    let mut pending: Option<Vec<(String, String)>> = None;
    for raw in text.lines() {
        let line = raw.trim();
        if line.is_empty() {
            continue;
        }
        if let Some(rest) = line.strip_prefix("#EXT-X-STREAM-INF:") {
            pending = Some(parse_attrs(rest));
        } else if let Some(rest) = line.strip_prefix("#EXT-X-MEDIA:") {
            let attrs = parse_attrs(rest);
            if attr(&attrs, "TYPE") == Some("AUDIO") {
                let yes = |name| attr(&attrs, name) == Some("YES");
                audio.push(AudioRendition {
                    group: attr(&attrs, "GROUP-ID").unwrap_or_default().to_string(),
                    url: attr(&attrs, "URI").and_then(|u| base.join(u).ok()),
                    default: yes("DEFAULT"),
                    autoselect: yes("AUTOSELECT"),
                });
            }
        } else if line.starts_with('#') {
            continue;
        } else if let Some(attrs) = pending.take() {
            if let Ok(url) = base.join(line) {
                let text = |name| attr(&attrs, name).map(str::to_string);
                variants.push(Variant {
                    url,
                    bandwidth: attr(&attrs, "BANDWIDTH")
                        .and_then(|v| v.parse().ok())
                        .unwrap_or(0),
                    resolution: text("RESOLUTION"),
                    codecs: text("CODECS"),
                    audio_group: text("AUDIO"),
                });
            }
        }
    }
    MasterPlaylist { variants, audio }
}

fn parse_media(text: &str, base: &Url) -> Result<MediaPlaylist> {
    let mut segments: Vec<MediaSegment> = Vec::new();
    let mut inits = Vec::new();
    let mut endlist = false;
    let mut media_seq: u64 = 0;
    let mut cur_key: Option<KeyInfo> = None;
    let mut next_is_segment = false;
    let mut next_range: Option<(u64, Option<u64>)> = None;
    let mut idx: u64 = 0;

    for raw in text.lines() {
        let line = raw.trim();
        if line.is_empty() {
            continue;
        }
        if let Some(rest) = line.strip_prefix("#EXT-X-MEDIA-SEQUENCE:") {
            media_seq = rest.trim().parse().unwrap_or(0);
        } else if let Some(rest) = line.strip_prefix("#EXT-X-KEY:") {
            // METHOD=NONE means "encryption turned off" → treat as plaintext.
            cur_key = Some(parse_key(rest, base)).filter(|k| k.method != KeyMethod::None);
        } else if let Some(rest) = line.strip_prefix("#EXT-X-MAP:") {
            let attrs = parse_attrs(rest);
            if let Some(url) = attr(&attrs, "URI").and_then(|u| base.join(u).ok()) {
                let range = attr(&attrs, "BYTERANGE")
                    .and_then(parse_range)
                    .map(|(len, start)| ByteRange {
                        start: start.unwrap_or(0),
                        len,
                    });
                inits.push(InitSegment {
                    url,
                    range,
                    key: cur_key.clone(),
                });
            }
        } else if let Some(rest) = line.strip_prefix("#EXT-X-BYTERANGE:") {
            next_range = parse_range(rest);
        } else if line.starts_with("#EXTINF") {
            next_is_segment = true;
        } else if line == "#EXT-X-ENDLIST" {
            endlist = true;
        } else if line.starts_with('#') {
            continue;
        } else if next_is_segment {
            next_is_segment = false;
            let url = base
                .join(line)
                .map_err(|e| anyhow!("bad segment url {line:?}: {e}"))?;
            // a range without an offset follows the last one of the same file
            let range = next_range.take().map(|(len, start)| ByteRange {
                start: start.unwrap_or_else(|| {
                    segments
                        .last()
                        .filter(|s| s.url == url)
                        .and_then(|s| s.range)
                        .map_or(0, |r| r.start + r.len)
                }),
                len,
            });
            segments.push(MediaSegment {
                url,
                range,
                init: inits.len().checked_sub(1),
                key: cur_key.clone(),
                seq: media_seq + idx,
            });
            idx += 1;
        }
    }
    Ok(MediaPlaylist {
        segments,
        inits,
        endlist,
    })
}

/// `<length>[@<offset>]`.
fn parse_range(s: &str) -> Option<(u64, Option<u64>)> {
    let (len, start) = match s.trim().split_once('@') {
        Some((len, start)) => (len, Some(start.trim().parse().ok()?)),
        None => (s.trim(), None),
    };
    let len = len.trim().parse().ok().filter(|&n| n > 0)?;
    start.unwrap_or(0u64).checked_add(len)?;
    Some((len, start))
}

fn parse_key(rest: &str, base: &Url) -> KeyInfo {
    let attrs = parse_attrs(rest);
    let method = match attr(&attrs, "METHOD") {
        Some(m) if m.eq_ignore_ascii_case("AES-128") => KeyMethod::Aes128,
        // and SAMPLE-AES-CTR, or anything newer: not plaintext
        Some(m) if !m.eq_ignore_ascii_case("NONE") => KeyMethod::SampleAes,
        _ => KeyMethod::None,
    };
    let uri = if method == KeyMethod::None {
        None
    } else {
        attr(&attrs, "URI").and_then(|u| base.join(u).ok())
    };
    let iv = attr(&attrs, "IV").and_then(parse_hex_iv);
    KeyInfo { method, uri, iv }
}

/// IV for AES-128 when the key tag omits one: the segment's media sequence number
/// as a big-endian 128-bit value (RFC 8216 §5.2).
pub fn derive_iv(seq: u64) -> [u8; 16] {
    let mut iv = [0u8; 16];
    iv[8..].copy_from_slice(&seq.to_be_bytes());
    iv
}

/// Decrypt one AES-128-CBC segment in place (PKCS7-padded), returning the
/// plaintext. `data` is consumed to avoid a copy.
pub fn decrypt_segment(mut data: Vec<u8>, key: &[u8; 16], iv: &[u8; 16]) -> Result<Vec<u8>> {
    use aes::Aes128;
    use cbc::cipher::{block_padding::Pkcs7, BlockModeDecrypt, KeyIvInit};
    type Dec = cbc::Decryptor<Aes128>;

    let len = {
        let pt = Dec::new(key.into(), iv.into())
            .decrypt_padded::<Pkcs7>(&mut data)
            .map_err(|_| anyhow!("AES-128 decrypt failed (bad key or padding)"))?;
        pt.len()
    };
    data.truncate(len);
    Ok(data)
}

// ── attribute-list parsing ──────────────────────────────────────────────────

/// Split an HLS attribute list (`A=1,B="x,y",C=3`) into pairs, honouring quotes.
fn parse_attrs(s: &str) -> Vec<(String, String)> {
    let b = s.as_bytes();
    let n = b.len();
    let mut out = Vec::new();
    let mut i = 0;
    while i < n {
        let key_start = i;
        while i < n && b[i] != b'=' {
            i += 1;
        }
        if i >= n {
            break;
        }
        let key = s[key_start..i].trim().to_string();
        i += 1; // '='
        let value = if i < n && b[i] == b'"' {
            i += 1;
            let vs = i;
            while i < n && b[i] != b'"' {
                i += 1;
            }
            let v = s[vs..i].to_string();
            while i < n && b[i] != b',' {
                i += 1; // past closing quote to the comma
            }
            v
        } else {
            let vs = i;
            while i < n && b[i] != b',' {
                i += 1;
            }
            s[vs..i].trim().to_string()
        };
        out.push((key, value));
        if i < n && b[i] == b',' {
            i += 1;
        }
    }
    out
}

fn attr<'a>(attrs: &'a [(String, String)], name: &str) -> Option<&'a str> {
    attrs
        .iter()
        .find(|(k, _)| k.eq_ignore_ascii_case(name))
        .map(|(_, v)| v.as_str())
}

fn parse_hex_iv(s: &str) -> Option<[u8; 16]> {
    let h = s.trim();
    let h = h
        .strip_prefix("0x")
        .or_else(|| h.strip_prefix("0X"))
        .unwrap_or(h);
    if h.len() != 32 {
        return None;
    }
    let mut iv = [0u8; 16];
    for (i, slot) in iv.iter_mut().enumerate() {
        *slot = u8::from_str_radix(&h[i * 2..i * 2 + 2], 16).ok()?;
    }
    Some(iv)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn base() -> Url {
        Url::parse("https://cdn.example.com/v/playlist.m3u8").unwrap()
    }

    #[test]
    fn master_picks_highest_bitrate() {
        let text = "#EXTM3U\n\
            #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\n\
            low/index.m3u8\n\
            #EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720,CODECS=\"avc1,mp4a\"\n\
            hi/index.m3u8\n";
        let Playlist::Master(MasterPlaylist { variants: vs, .. }) = parse(text, &base()).unwrap()
        else {
            panic!("expected master");
        };
        assert_eq!(vs.len(), 2);
        let best = pick_best(&vs).unwrap();
        assert_eq!(best.bandwidth, 2_500_000);
        assert_eq!(best.url.as_str(), "https://cdn.example.com/v/hi/index.m3u8");
        assert_eq!(best.resolution.as_deref(), Some("1280x720"));
    }

    fn picked(text: &str) -> (String, Option<String>) {
        let Playlist::Master(m) = parse(text, &base()).unwrap() else {
            panic!("expected master");
        };
        let (v, a) = m.pick().unwrap();
        let path = |u: &Url| u.path().to_string();
        (path(&v.url), a.map(path))
    }

    #[test]
    fn picks_the_default_sound_of_the_best_picture() {
        let text = "#EXTM3U\n\
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"fr\",AUTOSELECT=YES,URI=\"fr.m3u8\"\n\
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"en\",DEFAULT=YES,URI=\"en.m3u8\"\n\
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"in\",NAME=\"en\",DEFAULT=YES\n\
            #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"s\",NAME=\"en\",URI=\"subs.m3u8\"\n\
            #EXT-X-STREAM-INF:BANDWIDTH=900,AUDIO=\"in\"\nlow.m3u8\n\
            #EXT-X-STREAM-INF:BANDWIDTH=2000,AUDIO=\"a\"\nhi.m3u8\n";
        assert_eq!(
            picked(text),
            ("/v/hi.m3u8".into(), Some("/v/en.m3u8".into()))
        );
        // no address: the sound is in the variant
        let text = text.replace("BANDWIDTH=900", "BANDWIDTH=9000");
        assert_eq!(picked(&text), ("/v/low.m3u8".into(), None));
    }

    #[test]
    fn prefers_aac_to_dolby_at_the_same_picture() {
        let text = "#EXTM3U\n\
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"aac\",NAME=\"en\",URI=\"aac.m3u8\"\n\
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"dd\",NAME=\"en\",URI=\"dd.m3u8\"\n\
            #EXT-X-STREAM-INF:BANDWIDTH=9,RESOLUTION=9x9,CODECS=\"avc1.1,ec-3\",AUDIO=\"dd\"\n1.m3u8\n\
            #EXT-X-STREAM-INF:BANDWIDTH=8,RESOLUTION=9x9,CODECS=\"avc1.1,mp4a\",AUDIO=\"aac\"\n2.m3u8\n\
            #EXT-X-STREAM-INF:BANDWIDTH=7,RESOLUTION=5x5,CODECS=\"avc1.1,mp4a\",AUDIO=\"aac\"\n3.m3u8\n";
        assert_eq!(
            picked(text),
            ("/v/2.m3u8".into(), Some("/v/aac.m3u8".into()))
        );
        // a sharper picture is worth more than the sound's format
        let text = text.replacen("9x9", "20x20", 1);
        assert_eq!(
            picked(&text),
            ("/v/1.m3u8".into(), Some("/v/dd.m3u8".into()))
        );
    }

    #[test]
    fn byte_ranges_carry_on_within_a_file() {
        let text = "#EXTM3U\n\
            #EXT-X-MAP:URI=\"a.mp4\",BYTERANGE=\"700@0\"\n\
            #EXTINF:4,\n#EXT-X-BYTERANGE:100@700\na.mp4\n\
            #EXTINF:4,\n#EXT-X-BYTERANGE:50\na.mp4\n\
            #EXT-X-MAP:URI=\"b.mp4\"\n\
            #EXTINF:4,\nb.m4s\n#EXT-X-ENDLIST\n";
        let Playlist::Media(m) = parse(text, &base()).unwrap() else {
            panic!("expected media");
        };
        let at = |start, len| Some(ByteRange { start, len });
        assert_eq!(m.inits[0].range, at(0, 700));
        assert_eq!(m.segments[0].range, at(700, 100));
        assert_eq!(m.segments[1].range, at(800, 50));
        assert_eq!(m.segments[2].range, None);
        let inits: Vec<_> = m.segments.iter().map(|s| s.init).collect();
        assert_eq!(inits, [Some(0), Some(0), Some(1)]);
    }

    #[test]
    fn unknown_encryption_is_not_plaintext() {
        let text = "#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES-CTR,URI=\"k\"\n\
            #EXTINF:1,\na.m4s\n#EXT-X-ENDLIST\n";
        let Playlist::Media(m) = parse(text, &base()).unwrap() else {
            panic!("expected media");
        };
        let key = m.segments[0].key.as_ref().unwrap();
        assert_eq!(key.method, KeyMethod::SampleAes);
    }

    #[test]
    fn media_segments_and_endlist() {
        let text = "#EXTM3U\n\
            #EXT-X-VERSION:3\n\
            #EXT-X-TARGETDURATION:10\n\
            #EXT-X-MEDIA-SEQUENCE:0\n\
            #EXTINF:9.0,\n\
            seg0.ts\n\
            #EXTINF:9.0,\n\
            https://other.example.com/seg1.ts\n\
            #EXTINF:3.0,\n\
            seg2.ts\n\
            #EXT-X-ENDLIST\n";
        let Playlist::Media(m) = parse(text, &base()).unwrap() else {
            panic!("expected media");
        };
        assert!(m.endlist);
        assert!(m.inits.is_empty());
        assert_eq!(m.segments.len(), 3);
        // relative resolves against the playlist dir; absolute is kept as-is
        assert_eq!(
            m.segments[0].url.as_str(),
            "https://cdn.example.com/v/seg0.ts"
        );
        assert_eq!(
            m.segments[1].url.as_str(),
            "https://other.example.com/seg1.ts"
        );
        assert!(m.segments.iter().all(|s| s.key.is_none()));
        assert_eq!(m.segments[2].seq, 2);
    }

    #[test]
    fn live_playlist_has_no_endlist() {
        let text = "#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6.0,\nseg.ts\n";
        let Playlist::Media(m) = parse(text, &base()).unwrap() else {
            panic!("expected media");
        };
        assert!(!m.endlist);
    }

    #[test]
    fn encrypted_with_map_and_explicit_iv() {
        let text = "#EXTM3U\n\
            #EXT-X-MAP:URI=\"init.mp4\"\n\
            #EXT-X-KEY:METHOD=AES-128,URI=\"https://k.example.com/key.bin\",IV=0x000102030405060708090a0b0c0d0e0f\n\
            #EXTINF:4.0,\n\
            seg0.m4s\n\
            #EXTINF:4.0,\n\
            seg1.m4s\n\
            #EXT-X-ENDLIST\n";
        let Playlist::Media(m) = parse(text, &base()).unwrap() else {
            panic!("expected media");
        };
        assert_eq!(
            m.inits[0].url.as_str(),
            "https://cdn.example.com/v/init.mp4"
        );
        let k = m.segments[0].key.as_ref().unwrap();
        assert_eq!(k.method, KeyMethod::Aes128);
        assert_eq!(
            k.uri.as_ref().unwrap().as_str(),
            "https://k.example.com/key.bin"
        );
        assert_eq!(k.iv.unwrap()[15], 0x0f);
    }

    #[test]
    fn method_none_clears_encryption() {
        let text = "#EXTM3U\n\
            #EXT-X-KEY:METHOD=AES-128,URI=\"k\"\n\
            #EXTINF:1,\na.ts\n\
            #EXT-X-KEY:METHOD=NONE\n\
            #EXTINF:1,\nb.ts\n#EXT-X-ENDLIST\n";
        let Playlist::Media(m) = parse(text, &base()).unwrap() else {
            panic!("expected media");
        };
        assert!(m.segments[0].key.is_some());
        assert!(m.segments[1].key.is_none());
    }

    #[test]
    fn derive_iv_from_sequence() {
        assert_eq!(derive_iv(1)[15], 1);
        assert_eq!(derive_iv(1)[..8], [0u8; 8]);
        assert_eq!(derive_iv(0x0102), derive_iv(258));
    }

    #[test]
    fn aes128_round_trip() {
        use aes::Aes128;
        use cbc::cipher::{block_padding::Pkcs7, BlockModeEncrypt, KeyIvInit};
        type Enc = cbc::Encryptor<Aes128>;

        let key = [0x11u8; 16];
        let iv = derive_iv(42);
        let plain = b"the quick brown fox jumps over 13 lazy dogs!!".to_vec();

        let mut buf = plain.clone();
        let pad_len = 16 - (buf.len() % 16);
        buf.resize(buf.len() + pad_len, 0); // room for PKCS7 padding
        let ct_len = Enc::new(&key.into(), &iv.into())
            .encrypt_padded::<Pkcs7>(&mut buf, plain.len())
            .unwrap()
            .len();
        buf.truncate(ct_len);

        let decrypted = decrypt_segment(buf, &key, &iv).unwrap();
        assert_eq!(decrypted, plain);
    }
}
