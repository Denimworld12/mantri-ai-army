//! Turning what a Windows program printed into text.
//!
//! `wsl.exe` writes UTF-16 (little-endian, often without a byte-order mark)
//! unless `WSL_UTF8=1` is set, and some of its messages ignore that setting.
//! `reg.exe` and PowerShell write the console's code page, which for what
//! MANTRI asks is plain ASCII. So every output is decoded here, whatever it
//! is, before anything reads it.

/// Decodes a program's output: UTF-16LE (with or without a byte-order
/// mark), UTF-16BE with a mark, or UTF-8 (with or without a mark). Line
/// ends become `\n`, and stray NULs are dropped.
pub fn decode(bytes: &[u8]) -> String {
    let text = if let Some(rest) = bytes.strip_prefix(&[0xFF, 0xFE]) {
        utf16(rest, false)
    } else if let Some(rest) = bytes.strip_prefix(&[0xFE, 0xFF]) {
        utf16(rest, true)
    } else if let Some(rest) = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]) {
        String::from_utf8_lossy(rest).into_owned()
    } else if looks_like_utf16le(bytes) {
        utf16(bytes, false)
    } else {
        String::from_utf8_lossy(bytes).into_owned()
    };
    text.replace("\r\n", "\n").replace('\r', "\n").replace('\0', "")
}

/// UTF-16LE text that is mostly ASCII has a NUL in most odd places. Real
/// UTF-8 has none, so a fair share of them settles it.
fn looks_like_utf16le(bytes: &[u8]) -> bool {
    if bytes.len() < 2 {
        return false;
    }
    let pairs = bytes.len() / 2;
    let odd_nuls = bytes.iter().skip(1).step_by(2).filter(|b| **b == 0).count();
    let even_nuls = bytes.iter().step_by(2).filter(|b| **b == 0).count();
    odd_nuls * 10 >= pairs * 3 && even_nuls * 10 < pairs
}

fn utf16(bytes: &[u8], big_endian: bool) -> String {
    let units: Vec<u16> = bytes
        .chunks(2)
        .map(|pair| {
            let (a, b) = (pair[0], *pair.get(1).unwrap_or(&0));
            if big_endian {
                u16::from_be_bytes([a, b])
            } else {
                u16::from_le_bytes([a, b])
            }
        })
        .collect();
    String::from_utf16_lossy(&units)
}

/// The lines of `text` with surrounding space trimmed, blank lines left out.
pub fn lines(text: &str) -> impl Iterator<Item = &str> {
    text.lines().map(str::trim).filter(|line| !line.is_empty())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn le(text: &str, bom: bool) -> Vec<u8> {
        let mut bytes = if bom { vec![0xFF, 0xFE] } else { vec![] };
        for unit in text.encode_utf16() {
            bytes.extend_from_slice(&unit.to_le_bytes());
        }
        bytes
    }

    #[test]
    fn decodes_utf16le_with_and_without_a_mark() {
        assert_eq!(decode(&le("Ubuntu\r\nMANTRI\r\n", false)), "Ubuntu\nMANTRI\n");
        assert_eq!(decode(&le("Ubuntu\r\n", true)), "Ubuntu\n");
    }

    #[test]
    fn decodes_utf16le_that_is_not_ascii() {
        // German wsl --version, with an umlaut.
        assert_eq!(decode(&le("WSL-Version: 2.4.4.0\r\nKernelversion: 5.15\r\nÄ\r\n", false)), "WSL-Version: 2.4.4.0\nKernelversion: 5.15\nÄ\n");
    }

    #[test]
    fn decodes_utf8_and_strips_a_mark_and_nuls() {
        assert_eq!(decode(b"WSL version: 2.4.4.0\r\n"), "WSL version: 2.4.4.0\n");
        assert_eq!(decode(b"\xEF\xBB\xBFok\r\n"), "ok\n");
        assert_eq!(decode(b"a\0b"), "ab");
        assert_eq!(decode(b""), "");
        assert_eq!(decode(b"x"), "x");
    }

    #[test]
    fn decodes_utf16be_with_a_mark() {
        let mut bytes = vec![0xFE, 0xFF];
        for unit in "ok".encode_utf16() {
            bytes.extend_from_slice(&unit.to_be_bytes());
        }
        assert_eq!(decode(&bytes), "ok");
    }

    #[test]
    fn lines_skip_blanks() {
        assert_eq!(lines("  a \n\n b\n").collect::<Vec<_>>(), vec!["a", "b"]);
    }
}
