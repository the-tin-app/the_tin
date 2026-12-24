import SwiftUI

/// The printable sync recovery page: the code as a QR, the same code typed out, the date, how to
/// restore, and a plain warning that the page opens the synced tin. One US Letter page, white,
/// rendered with the same `SheetPDF` machinery as the other printouts.
struct RecoveryPageView: View {
    let code: String
    let date: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("The Tin — sync recovery page").font(.system(size: 22, weight: .bold))
            Text("Made \(date.formatted(date: .long, time: .omitted))")
                .font(.system(size: 11)).foregroundStyle(.gray)

            Text("Anyone holding this page can open your synced tin. Keep it like a house key: somewhere safe, not in a photo or a shared folder.")
                .font(.system(size: 13, weight: .semibold))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.black, lineWidth: 1.5))

            HStack {
                Spacer()
                if let qr = LabelSheet.qrImage(text: RecoveryQR.payload(code: code), size: 216) {
                    Image(uiImage: qr).interpolation(.none).resizable().frame(width: 216, height: 216)
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("The same code, typed out").font(.system(size: 11)).foregroundStyle(.gray)
                Text(code).font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("To restore").font(.system(size: 13, weight: .bold))
                Text("1. Install The Tin on the new phone or iPad.")
                Text("2. Settings → Sync → Join With a Recovery Code.")
                Text("3. Tap Scan Recovery Page and point the camera at the code above, or type the code.")
                Text("The phone's own camera app does nothing with this code; it is not a link. Only The Tin reads it.")
                    .foregroundStyle(.gray)
            }
            .font(.system(size: 12))
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Text("Nobody else has a copy of this code, including The Tin. Lose it and every device, and the synced tin can't be recovered.")
                .font(.system(size: 10)).foregroundStyle(.gray)
        }
        .padding(54)
        .frame(width: SheetPDF.letter.width, height: SheetPDF.letter.height, alignment: .topLeading)
        .background(.white)
        .foregroundStyle(.black)
        .environment(\.colorScheme, .light)
    }

    /// Writes the page to a temporary PDF for the share sheet (Print, Save to Files, …). The caller
    /// deletes it when the sheet closes: the file holds the key.
    @MainActor
    static func makePDF(code: String, date: Date = Date()) async -> URL? {
        let data = await SheetPDF.render(pages: [RecoveryPageView(code: code, date: date)])
        guard !data.isEmpty else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("The Tin recovery page.pdf")
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .completeFileProtection)
            return url
        } catch { return nil }
    }
}
