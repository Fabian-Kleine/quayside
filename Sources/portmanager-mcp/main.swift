import Foundation
import PortKit

let server = MCPServer()
while let line = readLine() {
    guard !line.allSatisfy(\.isWhitespace), let reply = server.handle(line) else { continue }
    FileHandle.standardOutput.write(Data((reply + "\n").utf8))
}
