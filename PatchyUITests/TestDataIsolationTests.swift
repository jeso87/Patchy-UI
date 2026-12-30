import Testing
@testable import Patchy_UI

/// The hosted tests run inside the app. They must never read or write the person's own files.
@MainActor
@Suite struct TestDataIsolationTests {
    @Test func testsNeverUseTheRealGroupsFile() {
        let model = AppModel()
        #expect(AppModel.runsUnderTests)
        #expect(!model.groupStore.file.path.contains("Application Support/Patchy UI"))
        #expect(model.groupStore.file.path.hasPrefix(AppModel.testDataFolder.path))
    }
}
