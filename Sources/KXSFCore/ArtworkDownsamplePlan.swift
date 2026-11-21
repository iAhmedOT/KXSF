import Foundation

/// Sizing for decoding artwork no larger than it will be shown, when it is drawn
/// aspect-fill into a square (so the whole image is kept and the view crops it).
public enum ArtworkDownsamplePlan {
    /// The longer-side pixel limit to hand to an image decoder (e.g. ImageIO's
    /// `kCGImageSourceThumbnailMaxPixelSize`) so that the SHORTER side stays at least
    /// `fillSide` and the aspect ratio is unchanged. Returns nil when the source is already at
    /// or below that size (never upscale) or any input is not positive.
    public static func maxPixelSize(pixelWidth: Int, pixelHeight: Int, fillSide: Int) -> Int? {
        guard pixelWidth > 0, pixelHeight > 0, fillSide > 0 else { return nil }
        let shorter = min(pixelWidth, pixelHeight)
        let longer = max(pixelWidth, pixelHeight)
        guard shorter > fillSide else { return nil }
        // ceil(longer * fillSide / shorter) in integers.
        return (longer * fillSide + shorter - 1) / shorter
    }
}
