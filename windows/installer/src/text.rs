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
///
/// UTF-16LE without a mark is recognised by its NULs when it is mostly
/// ASCII, and otherwise when it is not UTF-8 but is clean UTF-16LE text
/// (see [`is_utf16le_text`]), as a message entirely in Chinese, Russian or
/// Japanese is.
pub fn decode(bytes: &[u8]) -> String {
    let text = if let Some(rest) = bytes.strip_prefix(&[0xFF, 0xFE]) {
        utf16(rest, false)
    } else if let Some(rest) = bytes.strip_prefix(&[0xFE, 0xFF]) {
        utf16(rest, true)
    } else if let Some(rest) = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]) {
        String::from_utf8_lossy(rest).into_owned()
    } else if looks_like_utf16le(bytes) || is_utf16le_text(bytes) {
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

/// Bytes that are not UTF-8 text but decode as UTF-16LE to text: an even
/// length, no unpaired surrogates, and no control characters other than
/// tab and line ends. Text with almost no ASCII has too few NULs for
/// [`looks_like_utf16le`]. Not UTF-8 text means not UTF-8 at all (Chinese,
/// Japanese), or UTF-8 only with control characters in it and every odd
/// byte below 0x20, as Cyrillic and Greek in UTF-16LE are (high bytes
/// 0x03 to 0x04, NUL for spaces). ASCII with terminal colour codes has
/// letters in odd places, so real UTF-8 output is not taken for UTF-16.
/// Legacy code-page output (cp1252 and the like) is mostly ASCII, so half
/// or more of its byte pairs are two printable ASCII bytes; such bytes are
/// refused as UTF-16 rather than decoded as CJK.
fn is_utf16le_text(bytes: &[u8]) -> bool {
    if bytes.is_empty() || bytes.len() % 2 != 0 {
        return false;
    }
    if let Ok(text) = std::str::from_utf8(bytes) {
        if is_text(text) || bytes.iter().skip(1).step_by(2).any(|b| *b >= 0x20) {
            return false;
        }
    }
    let ascii_pairs = bytes.chunks(2).filter(|p| p.iter().all(|b| (0x20..=0x7E).contains(b))).count();
    if ascii_pairs * 2 >= bytes.len() / 2 {
        return false;
    }
    char::decode_utf16(bytes.chunks(2).map(|pair| u16::from_le_bytes([pair[0], pair[1]])))
        .all(|c| c.is_ok_and(|c| !is_stray_control(c)))
}

fn is_text(text: &str) -> bool {
    !text.chars().any(is_stray_control)
}

fn is_stray_control(c: char) -> bool {
    c.is_control() && !matches!(c, '\r' | '\n' | '\t')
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

    // Synthetic: built with encode_utf16 here, not recorded from a Windows
    // PC in these languages.
    #[test]
    fn decodes_utf16le_with_no_ascii_at_all() {
        for said in ["没有已安装的分发。\r\n", "Нет установленных дистрибутивов.\r\n", "インストールされているディストリビューションはありません。\r\n", "无"] {
            assert_eq!(decode(&le(said, false)), said.replace("\r\n", "\n"), "{said}");
        }
    }

    #[test]
    fn utf8_and_bytes_that_are_not_utf16_text_stay_utf8() {
        // Valid UTF-8 of even length is never taken for UTF-16.
        assert_eq!(decode("没有已安装的分发".as_bytes()), "没有已安装的分发");
        assert_eq!(decode("Нет".as_bytes()), "Нет");
        // Odd length, an unpaired surrogate, or control characters: not text.
        assert!(!is_utf16le_text(b"\xff\xfe\x41"));
        assert!(!is_utf16le_text(&[0x00, 0xD8, 0x41, 0x00]));
        assert!(!is_utf16le_text(&[0x01, 0x00, 0xC0, 0x00]));
        assert!(!is_utf16le_text(b"ok\r\n"));
        // Terminal colour codes in ASCII output are not UTF-16.
        assert_eq!(decode(b"\x1b[1mok!\x1b[0m"), "\x1b[1mok!\x1b[0m");
        assert!(is_utf16le_text(&le("Нет\r\n\t", false)));
    }

    #[test]
    fn legacy_code_page_output_is_not_taken_for_utf16() {
        assert_eq!(decode(b"caf\xe9"), "caf\u{fffd}");
        let path = b"C:\\Users\\Zo\xeb\\x.exe";
        assert_eq!(path.len() % 2, 0);
        assert_eq!(decode(path), String::from_utf8_lossy(path));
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
