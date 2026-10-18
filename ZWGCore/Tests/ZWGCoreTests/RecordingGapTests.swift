import CoreGraphics
import Foundation
import Testing

@testable import ZWGCore

/// 现场笔画（2026-10-18 18:28:06，用户画「下一标签」= 屏幕上先上再右）。
///
/// 第 9→10 点之间丢了 183ms / 151.6pt：指针以 ~830pt/s 匀速走完，事件一个都没到。
/// 记录到的形状因此是「上 → 斜 → 右」三段，到原形状的距离 0.398（阈值 0.15）→ 未识别；
/// 补回拐角则是 0.0074。这一笔就是「拐角变成斜线」的原始现场（docs/ROADMAP.md §25）。
private let missingCornerPoints: [CGPoint] = [
    CGPoint(x: 904, y: 937), CGPoint(x: 906, y: 924), CGPoint(x: 908, y: 910),
    CGPoint(x: 908, y: 900), CGPoint(x: 906, y: 884), CGPoint(x: 904, y: 857),
    CGPoint(x: 903, y: 835), CGPoint(x: 901, y: 820), CGPoint(x: 901, y: 805),
    CGPoint(x: 1014, y: 704), CGPoint(x: 1022, y: 703), CGPoint(x: 1036, y: 703),
    CGPoint(x: 1069, y: 703), CGPoint(x: 1077, y: 703), CGPoint(x: 1094, y: 703),
    CGPoint(x: 1111, y: 703), CGPoint(x: 1115, y: 703), CGPoint(x: 1130, y: 704),
    CGPoint(x: 1133, y: 704),
]

/// 把采样点串成一条笔画；`gapAfterIndex` 处的时间间隔用 `gapDuration`，其余按 125Hz 左右。
private func stroke(
    _ points: [CGPoint],
    gapAfterIndex: Int? = nil,
    gapDuration: TimeInterval = 0.183
) -> Stroke {
    var result = Stroke(start: points[0], timestamp: 0)
    var time: TimeInterval = 0
    for index in 1..<points.count {
        time += (index - 1 == gapAfterIndex) ? gapDuration : 0.012
        result.append(points[index], timestamp: time, minDistance: 0, minInterval: 0)
    }
    return result
}

@Suite("记录断档：丢了一整段不该把形状判死")
struct RecordingGapTests {
    private func referenceConfig() throws -> WGConfig {
        let url = FixtureConfig.directory.appendingPathComponent("gestures.json")
        return try WGConfigCodec.decode(try Data(contentsOf: url)).config
    }

    /// 参考配置里「先上再右」的那条定义（屏幕坐标）。
    ///
    /// 按**形状**找而不是按名字找：手势名会随界面语言被翻译（`WGNameTranslator`），
    /// 名字在测试里不是一个稳定的键；而这里要断言的本来就是几何。
    private func upThenRightStoredPoints(in config: WGConfig) -> [CGPoint]? {
        for intent in config.general.intents {
            guard let points = intent.strokeStep?.drawingOrderPoints, points.count == 3 else { continue }
            let up = points[1].y < points[0].y - 1
            let right = points[2].x > points[1].x + 1
            if up, right { return points }
        }
        return nil
    }

    @Test("能从采样里认出「记录断掉」的那一段，且不误报")
    func findsTheGap() {
        let withGap = stroke(missingCornerPoints, gapAfterIndex: 8)
        let gaps = StrokeRecordingGaps.find(in: withGap)
        #expect(gaps.count == 1, "只应认出第 9→10 点那一个缺口")
        if let gap = gaps.first {
            #expect(gap.fromIndex == 8 && gap.toIndex == 9)
            #expect(abs(gap.chordLength - 151.6) < 1)
            #expect(abs(gap.duration - 0.183) < 0.001)
        }

        // 同一批点、没有缺口：一个都不该认出来（快速甩笔只会让弦变长，不会让间隔变成几十毫秒）。
        let withoutGap = stroke(missingCornerPoints)
        #expect(StrokeRecordingGaps.find(in: withoutGap).isEmpty)
    }

    @Test("现场那一笔：摘掉缺口段之后距离从 0.398 掉回阈值以内")
    func missingCornerStrokeIsRepaired() throws {
        let config = try referenceConfig()
        guard let storedPoints = upThenRightStoredPoints(in: config) else {
            Issue.record("参考配置里应当有「先上再右」的定义")
            return
        }
        let stored = StrokeStructure.make(from: storedPoints)!
        let live = StrokeStructure.make(from: missingCornerPoints)!

        let raw = StrokeStructure.distance(live, stored)
        #expect(raw > RecognitionSettings().structureThreshold, "现场数据本身应该是未识别的：\(raw)")
        #expect(live.segments.count == 3, "丢了一段的形状被简化成三段，实测 \(live.segments.count)")

        let repaired = live.removingRecordingGaps(in: stroke(missingCornerPoints, gapAfterIndex: 8))
        #expect(repaired.segments.count == 2)
        let fixed = StrokeStructure.distance(repaired, stored)
        #expect(fixed < RecognitionSettings().structureThreshold, "摘掉缺口段后应当命中：\(fixed)")
        // 剩下那点距离是手绘本身的抖动（第一臂偏 ~15°），不是缺口造成的；
        // 关键是它从「一段假拐角撑起来的 0.398」掉回了阈值以内。
        #expect(fixed < raw / 3, "这不是微调，是把一段假拐角整个去掉：\(raw) → \(fixed)")
    }

    @Test("整条链路：带缺口的「上右」能命中「Next Tab」")
    func recognizerMatchesTheGapStroke() throws {
        let config = try referenceConfig()
        let index = GestureIndex(target: config.general)
        let recognizer = GestureRecognizer()

        let match = recognizer.recognize(
            stroke: stroke(missingCornerPoints, gapAfterIndex: 8),
            button: .right,
            modifiers: [],
            in: index,
            triggerMatrix: .empty
        )
        #expect(match != nil, "带缺口的「上右」应当命中")
        #expect((match?.distance ?? 1) < RecognitionSettings().structureThreshold)

        // 命中的必须是同一种形状（先上再右），而不是被缺口带偏到别的形状上。
        if let points = match?.intent.strokeStep?.drawingOrderPoints, points.count == 3 {
            #expect(points[1].y < points[0].y - 1, "第一段应当朝上")
            #expect(points[2].x > points[1].x + 1, "第二段应当朝右")
        } else {
            Issue.record("命中的手势没有三点的定义")
        }
    }

    @Test("没有缺口时，结构一个段都不该动")
    func ordinaryStrokesAreUntouched() {
        let plain = stroke(missingCornerPoints)
        let live = StrokeStructure.make(from: plain.points)!
        #expect(live.removingRecordingGaps(in: plain) == live)
    }

    @Test("缺在一条直臂中间时，那一臂不能因为「跟弦同向」被误摘")
    func gapInsideAStraightArmKeepsTheArm() {
        // 一条向右的直线，中间丢了 160pt：弦与整条线同向，但占比（0.67）与那一整段的占比（1.0）
        // 差得远，所以不能被摘 —— 摘了就等于把整条手臂删掉。
        let points = [
            CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 0), CGPoint(x: 40, y: 0),
            CGPoint(x: 200, y: 0), CGPoint(x: 220, y: 0), CGPoint(x: 240, y: 0),
        ]
        let withGap = stroke(points, gapAfterIndex: 2)
        #expect(StrokeRecordingGaps.find(in: withGap).count == 1, "这一笔确实有一段缺口")

        let live = StrokeStructure.make(from: points)!
        #expect(live.segments.count == 1, "六点一条直线应当简化成一段")
        #expect(live.removingRecordingGaps(in: withGap) == live, "直臂不应被摘掉")
    }
}
