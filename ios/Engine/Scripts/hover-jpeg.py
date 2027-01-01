#!/usr/bin/env python3
"""Hover: screenshots travel as JPEG, several times lighter than PNG. Patches the build copies; safe to run again."""

import sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent


def patch(path, changes):
    text = path.read_text()
    if "hover-jpeg" in text:
        return
    for before, after in changes:
        assert text.count(before) == 1, (path, before)
        text = text.replace(before, after)
    path.write_text(text)


if "rust" in sys.argv:
    src = root / ".build/glide-pairing/Rust/DeviceHubFFI/src"
    patch(
        src / "png.rs",
        [
            (
                "#[cfg(test)]\nmod tests {",
                """/// hover-jpeg: the size from a JPEG frame header. Checks the framing only.
pub(crate) fn validate_jpeg(bytes: &[u8]) -> Result<PngDimensions, PngError> {
    if bytes.len() > MAX_PNG_BYTES || bytes.get(..3) != Some(b"\\xff\\xd8\\xff") {
        return Err(PngError);
    }
    let mut at = 2_usize;
    loop {
        let head = bytes.get(at..at + 4).ok_or(PngError)?;
        let length = usize::from(u16::from_be_bytes([head[2], head[3]]));
        if head[0] != 0xff || length < 2 {
            return Err(PngError);
        }
        match head[1] {
            0xff => {
                at += 1;
                continue;
            }
            0xc0..=0xc3 | 0xc5..=0xc7 | 0xc9..=0xcb | 0xcd..=0xcf => {
                let frame = bytes.get(at + 5..at + 9).ok_or(PngError)?;
                let height = u32::from(u16::from_be_bytes([frame[0], frame[1]]));
                let width = u32::from(u16::from_be_bytes([frame[2], frame[3]]));
                if width == 0 || height == 0 || width > MAX_DIMENSION || height > MAX_DIMENSION
                    || u64::from(width) * u64::from(height) > MAX_PIXELS
                {
                    return Err(PngError);
                }
                return Ok(PngDimensions { width, height });
            }
            0xda | 0xd9 => return Err(PngError),
            _ => at += 2 + length,
        }
    }
}

#[cfg(test)]
mod jpeg_tests {
    use super::*;
    #[test]
    fn reads_the_size_and_refuses_the_rest() {
        let good = b"\\xff\\xd8\\xff\\xe0\\x00\\x04ab\\xff\\xc0\\x00\\x0b\\x08\\x0a\\x3e\\x04\\xb6\\x03";
        assert_eq!(validate_jpeg(good), Ok(PngDimensions { width: 1206, height: 2622 }));
        for cut in 0..good.len() - 1 {
            assert!(validate_jpeg(&good[..cut]).is_err());
        }
        assert!(validate_jpeg(b"\\xff\\xd8\\xff\\xda\\x00\\x02").is_err());
    }
}

#[cfg(test)]
mod tests {""",
            )
        ],
    )
    patch(
        src / "protocol.rs",
        [
            (
                "screenshot_client.take_screenshot(None, ImageFormat::Png)",
                "screenshot_client.take_screenshot(None, ImageFormat::Jpeg) /* hover-jpeg */",
            ),
            (
                "validate_png(&screenshot).map_err",
                "crate::png::validate_jpeg(&screenshot).or_else(|_| validate_png(&screenshot)).map_err",
            ),
        ],
    )
if "swift" in sys.argv:
    patch(
        root / ".build/devicehub/Packages/DeviceHubKit/Sources/DeviceHubTransport/NativeSessionOperationModels.swift",
        [
            (
                "        guard\n            bytes.count >= 33,\n",
                """        // hover-jpeg: decoded, and its size checked, where the frame is read.
        if bytes.prefix(3) == Data([0xFF, 0xD8, 0xFF]) {
            guard
                bytes.count >= 33, bytes.count <= Self.maximumByteCount,
                pixelSize.width > 0, pixelSize.height > 0,
                pixelSize.width <= Self.maximumDimension, pixelSize.height <= Self.maximumDimension,
                pixelSize.width <= Self.maximumPixelCount / pixelSize.height
            else { throw NativeSessionContractError.invalidScreenshot }
            self.bytes = bytes
            self.pixelSize = pixelSize
            return
        }
        guard
            bytes.count >= 33,
""",
            )
        ],
    )
