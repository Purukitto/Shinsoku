use std::fs::File;
use std::io::{self, Read};

const CHUNK: usize = 256 * 1024;

/// Buffered file reader that can look ahead any distance.
pub(crate) struct Reader {
    file: File,
    buf: Vec<u8>,
    pos: usize,
    eof: bool,
}

impl Reader {
    pub fn new(file: File) -> Self {
        Self {
            file,
            buf: Vec::with_capacity(CHUNK),
            pos: 0,
            eof: false,
        }
    }

    /// At least `n` bytes from here without consuming them; fewer only at the
    /// end of the file.
    pub fn peek(&mut self, n: usize) -> io::Result<&[u8]> {
        if self.buf.len() - self.pos < n && !self.eof {
            self.buf.drain(..self.pos);
            self.pos = 0;
            while self.buf.len() < n && !self.eof {
                let want = CHUNK.max(n - self.buf.len()) as u64;
                let got = (&mut self.file).take(want).read_to_end(&mut self.buf)?;
                self.eof = (got as u64) < want;
            }
        }
        Ok(&self.buf[self.pos..])
    }

    /// Step past `n` bytes already seen by [`Self::peek`].
    pub fn skip(&mut self, n: usize) {
        self.pos = (self.pos + n).min(self.buf.len());
    }
}
