import Testing
@testable import ASRSpike

@Suite("cerDistance")
struct CERTests {

    @Test("完全相同 → 0.0")
    func identicalStrings() {
        #expect(cerDistance(ref: "你好世界", hyp: "你好世界") == 0.0)
    }

    @Test("全错等长 → 1.0")
    func allWrong() {
        #expect(cerDistance(ref: "ABCD", hyp: "WXYZ") == 1.0)
    }

    @Test("插/删/替换混合 → 手算值")
    func mixed() {
        // ref="ABCD"(4), hyp="AXD" → 替换B→X, 删C: 编辑距离=2, CER=2/4=0.5
        #expect(abs(cerDistance(ref: "ABCD", hyp: "AXD") - 0.5) < 1e-9)
    }
}
