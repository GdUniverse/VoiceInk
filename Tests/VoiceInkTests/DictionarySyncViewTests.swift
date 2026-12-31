// 验证搜索可以找到文件夹同步设置，不访问实际数据库。
#if FORK_BUILD && LOCAL_BUILD
import Testing
// 内部搜索锚点用于核对用户能否从搜索结果定位到设置。
@testable import VoiceInk

@MainActor
struct DictionarySyncViewTests {
    @Test func searchFindsFolderSync() {
        #expect(AppSearchIndex.results(for: "iCloud").contains { $0.anchor == .dictionarySync })
    }
}
#endif
