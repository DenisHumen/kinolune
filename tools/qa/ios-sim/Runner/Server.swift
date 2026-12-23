// SPDX-License-Identifier: MPL-2.0
//
// QA-019: reads and touches the simulator for ksim.py. One test that never
// ends by itself: it takes one JSON object per connection on 127.0.0.1 and
// answers with one.
import Network
import XCTest

final class Server: XCTestCase {
    private var app = XCUIApplication(bundleIdentifier: "app.kinolune")
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var requests: [(NWConnection, [String: Any])] = []
    private var stopped = false

    func testServe() throws {
        continueAfterFailure = true
        let port = NWEndpoint.Port(ProcessInfo.processInfo.environment["KSIM_PORT"] ?? "8127")!
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            self?.read(connection, Data())
        }
        listener.start(queue: .main)
        while !stopped {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            while !requests.isEmpty {
                let (connection, request) = requests.removeFirst()
                answer(connection, handle(request))
            }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        listener.cancel()
    }

    private func read(_ connection: NWConnection, _ before: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, done, error in
            let all = before + (data ?? Data())
            if all.last == 10 {
                let object = try? JSONSerialization.jsonObject(with: all) as? [String: Any]
                self?.requests.append((connection, object ?? [:]))
            } else if done || error != nil {
                connection.cancel()
            } else {
                self?.read(connection, all)
            }
        }
    }

    private func answer(_ connection: NWConnection, _ reply: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
        connection.send(content: data, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: Commands

    private func handle(_ request: [String: Any]) -> [String: Any] {
        if let bundle = request["bundle"] as? String { app = XCUIApplication(bundleIdentifier: bundle) }
        let x = request["x"] as? Double ?? 0, y = request["y"] as? Double ?? 0
        switch request["do"] as? String {
        case "tree": return tree()
        // A finger stays a moment: remote views (the Files picker) miss an instant tap.
        case "tap": point(x, y).press(forDuration: 0.08)
        case "double": point(x, y).doubleTap()
        case "hold": point(x, y).press(forDuration: request["seconds"] as? Double ?? 1)
        case "drag":
            let to = point(request["x2"] as? Double ?? 0, request["y2"] as? Double ?? 0)
            point(x, y).press(forDuration: 0.05, thenDragTo: to, withVelocity: .default, thenHoldForDuration: 0)
        case "type":
            guard app.keyboards.firstMatch.waitForExistence(timeout: 3) else { return ["error": "no keyboard on screen"] }
            app.typeText(request["text"] as? String ?? "")
        case "home": XCUIDevice.shared.press(.home)
        case "rotate":
            let names: [String: UIDeviceOrientation] = [
                "portrait": .portrait, "left": .landscapeLeft, "right": .landscapeRight, "down": .portraitUpsideDown,
            ]
            guard let turn = names[request["to"] as? String ?? ""] else { return ["error": "unknown orientation"] }
            XCUIDevice.shared.orientation = turn
        case "ping": break
        case "stop": stopped = true
        default: return ["error": "unknown command"]
        }
        return ["ok": true]
    }

    private func point(_ x: Double, _ y: Double) -> XCUICoordinate {
        front().coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    /// A question of the system lies above the app and takes the touches.
    private func front() -> XCUIApplication {
        springboard.alerts.firstMatch.exists ? springboard : app
    }

    private func tree() -> [String: Any] {
        guard app.state == .runningForeground || springboard.alerts.firstMatch.exists else {
            return ["error": "Kinolune is not in front", "state": app.state.rawValue]
        }
        let system = springboard.alerts.firstMatch.exists
        do {
            let root = try system ? springboard.alerts.firstMatch.snapshot() : app.snapshot()
            var items: [[String: Any]] = []
            collect(root, 0, &items)
            let size = app.frame.size
            return ["items": items, "system": system, "width": size.width, "height": size.height]
        } catch {
            return ["error": "\(error)"]
        }
    }

    private func collect(_ element: XCUIElementSnapshot, _ depth: Int, _ items: inout [[String: Any]]) {
        let frame = element.frame
        if frame.width.isFinite, frame.height.isFinite, frame.minX.isFinite, frame.minY.isFinite {
            items.append([
                "depth": depth, "type": element.elementType.rawValue, "label": element.label,
                "value": element.value.map { "\($0)" } ?? "", "id": element.identifier,
                "placeholder": element.placeholderValue ?? "", "enabled": element.isEnabled,
                "selected": element.isSelected, "focused": element.hasFocus,
                "x": frame.minX, "y": frame.minY, "w": frame.width, "h": frame.height,
            ])
        }
        for child in element.children { collect(child, depth + 1, &items) }
    }
}
