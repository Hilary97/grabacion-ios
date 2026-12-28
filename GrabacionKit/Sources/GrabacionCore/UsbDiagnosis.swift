public struct UsbDiagnosis: Equatable, Sendable {
    public let ok: Bool
    public let title: String
    public let advice: String
}

/// iOS does not let apps read the USB bus, so this only knows what the audio system offers.
public func diagnoseUsb(inputs: [String], outputs: [String]) -> UsbDiagnosis {
    if let input = inputs.first {
        return UsbDiagnosis(ok: true, title: "Consola detectada: \(input)", advice: "El iPhone la reconoce como entrada de audio.")
    }
    if let output = outputs.first {
        return UsbDiagnosis(
            ok: false,
            title: "\(output) está conectada, pero no manda audio al iPhone",
            advice: "El iPhone solo la ve como salida. Buscá en la consola la opción de salida o grabación por USB."
        )
    }
    return UsbDiagnosis(
        ok: false,
        title: "El iPhone no ve ninguna entrada USB",
        advice: "Revisá que la consola esté encendida y que el cable sea de datos. "
            + "Si ya está todo bien, la consola no usa el estándar USB Audio (class compliant) que pide iOS."
    )
}
