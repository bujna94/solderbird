import Testing
@testable import PCBCore

struct DisplayTextTests {
    @Test func pinNames() {
        #expect(DisplayText.pinName("~{RESET}") == "R\u{0305}E\u{0305}S\u{0305}E\u{0305}T\u{0305}")
        #expect(DisplayText.pinName("DO/IO_{1}") == "DO/IO1")
        #expect(DisplayText.pinName("~{HOLD}/~{RESET}/IO_{3}") == "H\u{0305}O\u{0305}L\u{0305}D\u{0305}/R\u{0305}E\u{0305}S\u{0305}E\u{0305}T\u{0305}/IO3")
        #expect(DisplayText.pinName("GND") == "GND")
        #expect(DisplayText.pinName("~") == "")
        #expect(DisplayText.pinName("A{") == "A{")
    }

    @Test func summaries() {
        #expect(DisplayText.summary("Arduino Nano, http://www.mouser.com/pdfdocs/Gravitech_Arduino_Nano3_0.pdf") == "Arduino Nano")
        #expect(DisplayText.summary("SOIC-8 package") == "SOIC-8 package")
        #expect(DisplayText.summary("SOIC, 8 Pin (JEDEC MS-012AA, https://www.analog.com/media/en/package-pcb-resources/package/5325.pdf)") == "SOIC, 8 Pin (JEDEC MS-012AA)")
    }
}
