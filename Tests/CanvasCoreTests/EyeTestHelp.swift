import simd
@testable import CanvasCore

/// For tests where every screen picture has its own camera picture, taken and told at once.
extension FlatEye {
    mutating func update(cameraPoint: SIMD3<Float>?, time: Double) -> SIMD2<Float> {
        update(sights: cameraPoint.map { [Sight(point: $0, time: time, kind: steady ? .light : .eyes)] } ?? [], time: time)
    }
}
extension StageEye {
    mutating func update(cameraPoint: SIMD3<Float>?, lens: SIMD3<Float>, stage: FoldStage, time: Double) -> SIMD3<Float> {
        update(sights: cameraPoint.map { [Sight(point: $0, time: time, kind: steady ? .light : .eyes)] } ?? [], lens: lens, stage: stage, time: time)
    }
}
