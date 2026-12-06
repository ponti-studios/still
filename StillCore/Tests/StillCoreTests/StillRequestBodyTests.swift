import Foundation
import Testing

@testable import StillCore

@Test func zeroAndOneStayNumbersInARequestBody() throws {
  // The server rejects `priceCents: false`, and Swift is happy to call 0 and 1 Bools.
  let json = #"{"a":0,"b":1,"c":true,"d":false,"e":1.5,"f":[0,1],"g":{"h":0},"i":null}"#
  let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
  let encoder = JSONEncoder()
  encoder.outputFormatting = .sortedKeys
  let sent = try encoder.encode(AnyEncodable(value: object))
  #expect(String(decoding: sent, as: UTF8.self) == json)
}
