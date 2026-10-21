import CoreImage
import CoreImage.CIFilterBuiltins

/// Bonus image clean-up with Core Image, applied on the phone before a frame is sent:
/// brighten dark frames and gently sharpen slightly soft ones.
///
/// Split into a pure `plan(for:)` (unit-tested) and `apply(_:to:)` (the Core Image chain).
nonisolated struct ImageEnhancer: Sendable {
    struct Plan: Sendable, Equatable {
        /// Exposure change in stops (0 = none).
        var exposureEV: Double
        /// 0 ... 1, how much to lift the shadows.
        var shadowLift: Double
        /// CISharpenLuminance sharpness (0 = none).
        var sharpen: Double

        static let none = Plan(exposureEV: 0, shadowLift: 0, sharpen: 0)
        var isNone: Bool { self == .none }
    }

    /// Below this mean brightness a frame counts as dark.
    var darkThreshold = 0.28
    /// Frames this soft (but not hopeless) get light sharpening.
    var softSharpness: ClosedRange<Double> = 40...120

    func plan(for scores: FrameScores) -> Plan {
        var plan = Plan.none
        if scores.brightness < darkThreshold {
            // Darker frame → stronger lift, capped at +1.5 EV so noise stays acceptable.
            let darkness = (darkThreshold - scores.brightness) / darkThreshold
            plan.exposureEV = min(1.5, 0.5 + 1.0 * darkness)
            plan.shadowLift = 0.6
        }
        if softSharpness.contains(scores.sharpness) {
            plan.sharpen = 0.5
        }
        return plan
    }

    func apply(_ plan: Plan, to image: CIImage) -> CIImage {
        var output = image
        if plan.exposureEV > 0 {
            let exposure = CIFilter.exposureAdjust()
            exposure.inputImage = output
            exposure.ev = Float(plan.exposureEV)
            output = exposure.outputImage ?? output
        }
        if plan.shadowLift > 0 {
            let shadows = CIFilter.highlightShadowAdjust()
            shadows.inputImage = output
            shadows.shadowAmount = Float(plan.shadowLift)
            shadows.highlightAmount = 1
            output = shadows.outputImage ?? output
        }
        if plan.sharpen > 0 {
            let sharpen = CIFilter.sharpenLuminance()
            sharpen.inputImage = output
            sharpen.sharpness = Float(plan.sharpen)
            sharpen.radius = 1.5
            output = sharpen.outputImage ?? output
        }
        return output.cropped(to: image.extent)
    }
}
