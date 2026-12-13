import Metal
import XCTest
@testable import MetalComposerKit

final class ShaderCompileTests: XCTestCase {
    private var resources: RenderResources!

    override func setUpWithError() throws {
        resources = try RenderResources(device: try XCTUnwrap(MTLCreateSystemDefaultDevice()))
    }

    /// Waits on the main run loop until the background compile of `source` has finished.
    private func waitForCompile(_ source: String) {
        let deadline = Date().addingTimeInterval(20)
        while resources.isCompilingUserShader(source), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    func testCompilesRightAwayByDefault() {
        guard case .ready = resources.userShaderPipeline(source: ShaderLibrary.defaultUserShader) else {
            return XCTFail("the default shader should compile")
        }
        guard case .failed(let error) = resources.userShaderPipeline(source: "this is not metal") else {
            return XCTFail("broken source should fail")
        }
        XCTAssertFalse(error.message.isEmpty)
    }

    func testCompilesInTheBackgroundWhenAsked() {
        let source = ShaderLibrary.defaultUserShader + "\n// background"
        guard case .compiling = resources.userShaderPipeline(source: source, inBackground: true) else {
            return XCTFail("a new source should start compiling, not block")
        }
        XCTAssertTrue(resources.isCompilingUserShader(source))
        waitForCompile(source)
        guard case .ready = resources.userShaderPipeline(source: source, inBackground: true) else {
            return XCTFail("the compiled pipeline should be cached")
        }
    }
}
