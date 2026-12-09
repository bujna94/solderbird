import SwiftUI
import UniformTypeIdentifiers
import PCBCore
import PCBExport

extension EditorModel {
    /// Uploads the board's manufacturing files to PCBWay and opens the order
    /// page, already filled in, in the browser. Nothing is ordered until the
    /// user checks out there. A color PCBWay's upload can't take (pink) is
    /// saved instead, for its Advanced PCB order, unless the user picks
    /// another color.
    func orderFromPCBWay() {
        Task { await orderFromPCBWayAsking() }
    }

    private func orderFromPCBWayAsking() async {
        guard !isUploadingOrder, await mayRelease(.order), let byHand = await orderableMask() else { return }
        let mask = design.board.solderMask
        var details: String
        if byHand {
            details = "Solderbird saves the board's files and opens PCBWay's Advanced PCB order in the browser, for you to upload them there and choose \(mask.title.lowercased()) solder mask. You see the price before paying; nothing is ordered until you check out."
        } else {
            details = "Solderbird sends the board to PCBWay and opens your order in the browser, filled in. You see the price before paying; nothing is ordered until you check out."
            if mask != .green {
                // PCBWay's upload takes only the size and layer count; the order
                // page starts on green.
                details += "\n\nOn the order page, set Solder Mask to \(mask.title)\(mask.hasBlackSilkscreen ? " and Silkscreen to Black" : ""). PCBWay's upload can't choose it for you."
            }
        }
        // PCBWay's upload can't say whether the parts go on, so it's asked.
        let choice = Dialog.Choice(
            prompt: "Bare boards or assembled?",
            options: [
                Dialog.Option(title: "Bare boards", note: "You solder the parts on yourself. Sends the Gerbers and drill files."),
                Dialog.Option(title: "Assembled", note: "PCBWay buys the parts and solders them on. Also sends the parts list and where each part goes; turn on PCB Assembly on PCBWay's page."),
            ],
            selected: orderedAssembled.map { $0 ? 1 : 0 }
        )
        guard let answer = await confirmRelease(title: byHand ? "Save the files for PCBWay?" : "Order this board from PCBWay?", goAhead: byHand ? "Save Files" : "Upload", details: details, choice: choice),
              let option = answer.option
        else { return }
        let assembled = option == 1
        orderedAssembled = assembled

        let name = documentName.isEmpty ? "board" : documentName.replacingOccurrences(of: "/", with: "-")
        if byHand {
            await saveForAdvancedOrder(name: name, assembled: assembled, mask: mask)
            return
        }
        let design = design
        isUploadingOrder = true
        show("Sending the board to PCBWay…")
        Task {
            defer { isUploadingOrder = false }
            do {
                // Gerbers and pour fills take a moment on a big board; not on the main thread.
                let archive = try await Task.detached(priority: .userInitiated) {
                    try PCBWayUpload.archive(for: design, name: name, assembled: assembled)
                }.value
                let request = PCBWayUpload.request(archive: archive, name: name, design: design)
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw PCBWayUpload.Failure(errorDescription: "PCBWay answered with an error. Try again later, or export the files and upload them on pcbway.com.")
                }
                let page = try PCBWayUpload.orderPage(from: data)
                openExternally(page)
                let steps = [
                    assembled ? "Turn on PCB Assembly there; PCBWay checks the parts list by hand and quotes it, usually within 1–2 working days." : "",
                    mask == .green ? "" : "Set Solder Mask to \(mask.title) there.",
                ].filter { !$0.isEmpty }
                show((["Your PCBWay order is open in the browser."] + steps).joined(separator: " "))
            } catch {
                show("Couldn't send the board to PCBWay: \(error.localizedDescription)")
            }
        }
    }

    /// For a color PCBWay's upload can't take: the files PCBWay would get,
    /// saved where the user picks, then PCBWay's Advanced PCB order opened
    /// for them to upload there.
    private func saveForAdvancedOrder(name: String, assembled: Bool, mask: SolderMask) async {
        let request = SaveRequest(
            title: "Save the Files for PCBWay",
            message: "Upload this zip on PCBWay's Advanced PCB order, which opens next, and choose \(mask.title) solder mask there.",
            name: "\(name) for PCBWay.zip",
            types: [.zip]
        )
        let design = design
        isUploadingOrder = true
        defer { isUploadingOrder = false }
        do {
            guard let saved = try await Dialogs.save(request, write: { url in
                self.show("Making the board's files…")
                // Gerbers and pour fills take a moment on a big board; not on the main thread.
                let archive = try await Task.detached(priority: .userInitiated) {
                    try PCBWayUpload.archive(for: design, name: name, assembled: assembled)
                }.value
                try archive.write(to: url, options: .atomic)
                return url
            }) else { return }
            openExternally(PCBWayUpload.advancedOrderPage)
            show("Saved \(saved.lastPathComponent). On PCBWay's Advanced PCB order, now open in the browser, upload it, set Solder Mask to \(mask.title)\(assembled ? ", turn on PCB Assembly" : ""), then check the quote.")
        } catch {
            show("Couldn't save the board's files: \(error.localizedDescription)")
        }
    }

    /// Bare boards or assembled, as last chosen for this board (by its
    /// file). Nil the first time, so it's always a choice, as on the web.
    private var orderedAssembled: Bool? {
        get {
            let byBoard = UserDefaults.standard.dictionary(forKey: "orderAssembledByBoard") as? [String: Bool]
            return fileURL.flatMap { byBoard?[$0.path] }
        }
        set {
            let defaults = UserDefaults.standard
            if let newValue, let path = fileURL?.path {
                var byBoard = defaults.dictionary(forKey: "orderAssembledByBoard") as? [String: Bool] ?? [:]
                byBoard[path] = newValue
                defaults.set(byBoard, forKey: "orderAssembledByBoard")
            }
        }
    }

    /// PCBWay can't import a color only its Advanced PCB order makes (pink):
    /// says so, and offers to keep it, saved for the user to upload there,
    /// or a color PCBWay imports. True to keep it (by hand), false to upload,
    /// nil if the user cancels.
    private func orderableMask() async -> Bool? {
        let mask = design.board.solderMask
        guard mask.isPCBWayAdvanced else { return false }
        let color = mask.title.lowercased()
        let masks = SolderMask.allCases
        let answer = await Dialogs.ask(Dialog(
            title: "PCBWay can't import \(color) boards",
            message: "Its upload opens the standard order, which has no \(color). \(mask.title) is only on its Advanced PCB order, which costs more and takes longer.\n\nKeep \(color) and Solderbird saves the files for you to upload there yourself, or pick a color PCBWay can import.",
            buttons: ["Continue"],
            choice: Dialog.Choice(
                prompt: "Solder mask color",
                options: masks.map { option in
                    Dialog.Option(title: option == mask ? "\(option.title): upload by hand" : option.title, swatch: Theme.Board.soldermask(option))
                },
                selected: masks.firstIndex(of: mask) ?? 0,
                look: .menu
            )
        ))
        guard let answer, let index = answer.option, masks.indices.contains(index) else { return nil }
        let chosen = masks[index]
        if chosen == mask { return true }
        return perform(.setSolderMask(chosen)) ? false : nil
    }
}
