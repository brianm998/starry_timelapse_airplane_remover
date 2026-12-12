import Foundation
import StarCppBridge
import logging

public extension AlignmentWarpInfo {

    func toCodable() -> AlignmentWarpInfoCodable {
        let homographyArray: [Double]?

        if let wrapper = homography,
           let values = wrapper.homographyValues {
            homographyArray = values
        } else {
            homographyArray = nil
        }

        let state = AlignmentState(objcState: alignmentState) ?? .unknown
        if let h = homographyArray, !AlignmentWarpInfoCodable.usable(h) {
            Log.w("homography for frame \(frameIndex) is not usable (\(h.count) values or non-finite); storing none")
            return AlignmentWarpInfoCodable(
                homography: nil,
                deviation: 0,
                alignmentState: AlignmentWarpInfoCodable.downgraded(state),
                frameIndex: frameIndex
            )
        }

        return AlignmentWarpInfoCodable(
            homography: homographyArray,
            deviation: deviation.isFinite ? deviation : 0,
            alignmentState: state,
            frameIndex: frameIndex
        )
    }

    /// Reconstruct from Codable representation
    static func from(codable: AlignmentWarpInfoCodable) -> AlignmentWarpInfo {
        let homographyWrapper: MatWrapper?

        if let h = codable.homography {
            if AlignmentWarpInfoCodable.usable(h) {
                homographyWrapper = MatWrapper.fromHomographyValues(h)
            } else {
                Log.w("homography for frame \(codable.frameIndex) is not usable (\(h.count) values or non-finite); treating it as none")
                homographyWrapper = nil
            }
        } else {
            homographyWrapper = nil
        }

        return AlignmentWarpInfo(
          homography: homographyWrapper,
          deviation: codable.deviation,
          alignmentState: codable.alignmentState.objcValue ?? .unknown,
          frameIndex: codable.frameIndex
        )
    }
}
