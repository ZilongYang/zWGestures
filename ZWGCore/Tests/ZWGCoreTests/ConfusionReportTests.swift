import CoreGraphics
import Foundation
import Testing

@testable import ZWGCore

/// Diagnostic only: prints the gesture pairs that are close enough to be confused.
///
/// Hand-tuned shapes in a real configuration can sit surprisingly close together, and a pair that
/// is close to the match threshold will flip between the two depending on exactly how the stroke
/// is drawn. Running this over every gesture finds those pairs instead of discovering them one
/// user complaint at a time.
@Suite("诊断：手势之间的混淆距离")
struct ConfusionReportTests {
    private struct Entry {
        var name: String
        var directions: String
        var isSimple: Bool
        var path: [CGPoint]
        /// 原始绘制顺序点（屏幕坐标），用来按引擎的度量复算距离。
        var raw: [CGPoint]
    }

    private func entries() throws -> [Entry] {
        let directory = FixtureConfig.directory
        let config = try LegacyConfigImporter.load(from: directory).config
        let settings = GestureRecognizer().settings

        return config.general.intents.compactMap { intent in
            guard let stroke = intent.strokeStep else { return nil }
            return Entry(
                name: intent.name,
                directions: stroke.directionDescription,
                isSimple: stroke.isSimple,
                path: StrokeNormalizer.normalize(
                    stroke.drawingOrderPoints,
                    sampleCount: settings.sampleCount
                ),
                raw: stroke.drawingOrderPoints
            )
        }
    }

    @Test(
        "打印参考配置里彼此最接近的手势对"
    )
    func reportsClosePairs() throws {
        let all = try entries()
        let threshold = GestureRecognizer().settings.matchThreshold

        var pairs: [(Entry, Entry, CGFloat)] = []
        for i in all.indices {
            for j in all.indices where j > i {
                let distance = StrokeMatcher.distance(all[i].path, all[j].path)
                if distance < 0.30 {
                    pairs.append((all[i], all[j], distance))
                }
            }
        }
        pairs.sort { $0.2 < $1.2 }

        print("### CONFUSION-BEGIN 阈值=\(threshold)  有轨迹的手势 \(all.count) 条")
        for (a, b, distance) in pairs {
            let mark = distance <= threshold ? "★会被误判" : " 接近"
            print("""
            ### \(mark) 距离=\(String(format: "%.4f", distance)) \
            「\(a.name)」\(a.isSimple ? "简" : "曲")=\(a.directions) \
            与「\(b.name)」\(b.isSimple ? "简" : "曲")=\(b.directions)
            """)
        }
        print("### CONFUSION-END 距离 < 0.30 的共 \(pairs.count) 对")
    }

    @Test(
        "重新载入 与 其他窗口 必须能区分开"
    )
    func reloadAndOtherWindowsStayDistinct() throws {
        let all = try entries()
        let threshold = GestureRecognizer().settings.matchThreshold
        func entry(_ name: String) throws -> Entry {
            try #require(all.first { $0.name == name }, "配置里应有「\(name)」")
        }

        let reload = try entry("重新载入")
        let other = try entry("其他窗口")

        // 用户实际上画的是这两个形状；若 y 轴处理反了，它们会互相变成对方的形状
        #expect(reload.directions == "下右→上右")
        #expect(other.directions == "上右→下右")
        #expect(StrokeMatcher.distance(reload.path, other.path) > threshold * 1.5)

        // 引擎真正用的是「存储侧自己的度量」，所以能不能分开必须以它为准。这两条起终点相距很远，
        // 都归折线类，走结构度量。
        let settings = GestureRecognizer().settings
        let engineDistance = StrokeMatching.distance(
            livePoints: reload.raw, storedPoints: other.raw, settings: settings
        )
        #expect(
            engineDistance > settings.structureThreshold * 1.5,
            "引擎度量下「重新载入」与「其他窗口」只差 \(engineDistance)，区分余量不足"
        )
    }

    @Test(
        "打印可疑手势的原始方向"
    )
    func printsTheSuspects() throws {
        let directory = FixtureConfig.directory
        let config = try LegacyConfigImporter.load(from: directory).config

        print("### SUSPECT-BEGIN")
        for intent in config.general.intents {
            guard ["重新载入", "其他窗口", "下一应用", "上一个应用", "Reload", "Force Reload"]
                .contains(intent.name),
                let stroke = intent.strokeStep
            else { continue }

            print("### 「\(intent.name)」 IsSimple=\(stroke.isSimple)")
            print("###    P = \(stroke.points)")
            let path = stroke.drawingOrderPoints
                .map { "(\(Int($0.x)),\(Int($0.y)))" }
                .joined(separator: " -> ")
            print("###    绘制顺序(屏幕坐标) = \(path)")
            print("###    方向 = \(stroke.directionDescription)   总长 = \(Int(StrokeNormalizer.pathLength(stroke.drawingOrderPoints)))")
        }
        print("### SUSPECT-END")
    }
}

@Suite("诊断：结构阈值与「不同形状」的余量")
struct StructureThresholdMarginTests {
    /// 阈值只能提高，但不能提到让「真正不同的形状」互相撞上。
    ///
    /// 2026-10-20 把结构阈值从 0.15 提到 0.18，起因是用户一次 **0.1559** 的真实失败被卡在门外。
    /// 这条守卫把「还留着多少余量」固定下来：现在最近的一对真不同形状是 Enter 与 全屏/最小化
    /// （0.2833），要求阈值 ≤ 它的 2/3，即至少留 1/3 的空白。
    @Test("结构阈值必须离「真正不同的形状」留出足够余量")
    func structureThresholdKeepsSafeMargin() throws {
        let config = try LegacyConfigImporter.load(from: FixtureConfig.directory).config
        let settings = StrokeStructureSettings()
        let threshold = RecognitionSettings().structureThreshold

        var structures: [(String, StrokeStructure)] = []
        for intent in config.general.intents where intent.enabled {
            guard let stroke = intent.strokeStep else { continue }
            let points = stroke.drawingOrderPoints
            guard StrokeMatching.metric(forStoredPoints: points) == .structure,
                  let structure = StrokeStructure.make(from: points, settings: settings) else { continue }
            structures.append((intent.name, structure))
        }
        #expect(structures.count > 20)

        // 距离很小的成对手势是**本来就分不开**的重复/近义形状（拷贝/剪切、重新载入/下一应用…）：
        // 它们靠修饰键与列表顺序消歧，阈值高低都改变不了它们的胜负，所以不参与余量计算。
        // 0.10 这条线取的是「已经低于任何合理阈值」，不是随手挑的数。
        let alreadyIndistinguishable: CGFloat = 0.10
        var closest: (CGFloat, String, String) = (.infinity, "", "")
        for i in structures.indices {
            for j in structures.indices where j > i {
                let distance = StrokeStructure.distance(
                    structures[i].1,
                    structures[j].1,
                    settings: settings
                )
                guard distance > alreadyIndistinguishable, distance < closest.0 else { continue }
                closest = (distance, structures[i].0, structures[j].0)
            }
        }

        #expect(closest.0 > threshold * 1.5, """
            阈值 \(threshold) 离最近的不同形状「\(closest.1)」与「\(closest.2)」只有 \
            \(closest.0)，余量不足 —— 再提高阈值就会开始误判成别的形状
            """)
    }
}
