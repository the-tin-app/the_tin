import SwiftUI

/// Add/edit a collection entry — every contract field (qty, condition, grade,
/// pricePaid, acquiredAt, acquiredFrom); cardId is always set from the card.
struct EntryFormView: View {
    let card: CardRecord
    let groups: [CardGroup]
    var existing: CollectionEntry?
    var variants: [VariantPrice] = []   // per-printing prices, for the inline picker labels
    var conditions: [ConditionPrice] = []   // per-condition prices, for the inline picker labels
    var matrix: [MatrixPrice] = []      // printing×condition cells, for printing-aware labels
    /// The card's prices, so the slab footer can say which price values it (`slabPriceNote`).
    var price: PriceRecord? = nil
    var onCreateGroup: ((String) async -> String)? = nil
    /// Remove this card from the tin. Optional: the add sheet passes nothing, because a card that
    /// isn't saved yet has nothing to remove. Callers route this to `CollectionModel.deleteEntry`,
    /// which raises the undo offer — this form does not need its own.
    ///
    /// ⚠️ Declared BEFORE `onSave` deliberately. Every call site passes `onSave` as a trailing
    /// closure, and a trailing closure binds to the LAST parameter — putting this after `onSave`
    /// silently rebinds all five of them to the wrong one.
    var onDelete: ((CollectionEntry) async -> Void)? = nil
    /// Returns whether the entry was actually persisted; the form only dismisses on true, so a
    /// failed write never silently discards what the user typed.
    let onSave: (CollectionEntry) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hidesPrices) private var hidesPrices
    /// Label printing is owned by the app: this form dismisses itself on save, and a print flow
    /// owned by a dismissing view dies with it.
    @Environment(AppModel.self) private var app: AppModel?
    @FocusState private var fieldFocused: Bool
    @State private var groupId: String = ""
    @State private var newGroupName = ""
    @State private var qty = 1
    @State private var condition: CardCondition = .nm
    @State private var variant: CardVariant = .regular
    @State private var language: CardLanguage = .en
    @State private var grade: Grade? = nil
    @State private var pricePaidText = ""
    @State private var gradingFeeText = ""
    /// The currency this copy's amounts (paid, grading fee, sold for) are typed in. A copy holds
    /// one; it starts as the display currency and is saved only when there is an amount.
    @State private var amountCurrency: Currency = .usd
    @State private var hasAcquiredDate = false
    @State private var acquiredAt = Date()
    @State private var acquiredFrom = ""
    @State private var acquiredVia: AcquiredVia? = nil
    @State private var forTrade = false
    /// What `forTrade` was when the form opened, so the confirmation fires only on the
    /// false→true transition. A toast on every save of an already-flagged card is noise.
    @State private var wasForTrade = false
    /// Fixed for the life of the form so a photo taken BEFORE Save has a stable key. `save()`
    /// used to mint the id inline, which is too late — the file would be written under one id and
    /// the entry saved under another.
    @State private var entryId = ""
    @State private var photos = EntryPhotos()
    @State private var centering: Centering? = nil
    /// Owned here, not in the section, because the sheet it drives must hang off the Form's root
    /// — see `centeringEditor(...)`. Same reason `photoRequest` lives here.
    @State private var editingCentering = false
    /// Which photo tile was tapped. Lives here, not in the section, because the presentation it
    /// drives has to be attached to the Form's root — see `photoCapture(...)`.
    @State private var photoRequest: PhotoRequest?
    /// `populate()` is a one-shot; see the `onAppear` at the end of the body.
    @State private var populated = false
    /// Snapshot of the fields as populated, so Cancel/swipe-down can tell typed-then-abandoned
    /// from untouched (only dirty forms earn a discard confirmation).
    @State private var baseline: [String] = []
    @State private var confirmingDiscard = false
    @State private var confirmingRemove = false
    // The physical copy (COPIES.md).
    @State private var placeId: String = ""
    @State private var inPocket = false
    @State private var page = 1
    @State private var pocket = 1
    @State private var grader: GradingCompany = .psa
    @State private var gradeLabel = ""
    @State private var certNumber = ""
    @State private var note = ""
    @State private var tags: [String] = []

    private var collection: CollectionModel? { app?.collection }
    private var places: [Place] { (collection?.places ?? []).physical }
    private var selectedPlace: Place? { places.first { $0.id == placeId } }
    /// The copy as stored right now (publishing writes straight to the model, not through Save).
    private var stored: CollectionEntry? { collection?.allEntries.first { $0.id == entryId } }
    @State private var publishing = false
    /// The record shown before publishing (or, once published, what the label shows).
    @State private var previewing: PreviewedRecord?

    private var snapshot: [String] {
        [groupId, newGroupName, String(qty), condition.rawValue, variant.rawValue,
         grade.map(String.init(describing:)) ?? "", pricePaidText, gradingFeeText, amountCurrency.rawValue,
         hasAcquiredDate ? acquiredAt.description : "", acquiredFrom, String(forTrade),
         acquiredVia?.rawValue ?? "", photos.all.joined(separator: ","),
         centering?.summary ?? "", placeId, String(inPocket), String(page), String(pocket),
         grader.rawValue, gradeLabel, certNumber, note, language.rawValue,
         tags.joined(separator: ";")]
    }
    private var isDirty: Bool { snapshot != baseline }

    var body: some View {
        Form {
            Section(card.name) {
                if groups.isEmpty, onCreateGroup != nil {
                    // First card, no dividers yet: filing is optional — leave blank and it
                    // lands in the tin, same as a scan.
                    TextField("New divider name (optional)", text: $newGroupName)
                        .focused($fieldFocused)
                } else if !groups.isEmpty {
                    Picker("Divider", selection: $groupId) {
                        Text("No divider").tag("")
                        ForEach(groups.filter { !$0.isSmart }) { Text($0.name).tag($0.id) }
                    }
                }
                Stepper("Quantity: \(qty)", value: $qty, in: 1...999)
                // The language it's printed in. Not English means no dollar price: the copy shows
                // Cardmarket's euro price for all languages and stays out of dollar totals.
                Picker("Language", selection: $language) {
                    ForEach(CardLanguage.pickerOrder) { Text($0.appLabel).tag($0) }
                }
                if let note = CardLanguage.betaNote(for: language) {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                Picker("Printing", selection: $variant) {
                    ForEach(Self.validVariants(catalog: variants, current: existing?.variantValue)) {
                        Text(variantLabel($0)).tag($0)
                    }
                }
                // A graded card's condition IS its grade — the raw-condition picker only
                // applies (and only shows) when the copy is raw. Always all five conditions:
                // condition is a fact about the user's copy, not the catalog (2026-07-17) —
                // an unpriced pick just shows "no data" (PR #20 honesty rules).
                if grade == nil {
                    Picker("Condition", selection: $condition) {
                        ForEach(CardCondition.allCases) { Text(conditionLabel($0)).tag($0) }
                    }
                }
                Picker("Grade", selection: $grade) {
                    Text("Raw").tag(Grade?.none)
                    ForEach(Grade.allCases) { Text($0.label).tag(Grade?.some($0)) }
                }
            }
            Section("Acquisition") {
                // How the copy arrived. "Not recorded" is a real choice and the default: the
                // form used to assume you bought it, and nil must stay distinguishable from
                // an actual answer.
                Picker("Source", selection: $acquiredVia) {
                    Text("Not recorded").tag(AcquiredVia?.none)
                    ForEach(AcquiredVia.allCases) { Text($0.label).tag(AcquiredVia?.some($0)) }
                }
                TextField("Price paid — total (\(amountCurrency.code))", text: $pricePaidText)
                    .keyboardType(.decimalPad)
                    .focused($fieldFocused)
                if grade != nil {
                    TextField("Grading fee paid (\(amountCurrency.code))", text: $gradingFeeText)
                        .keyboardType(.decimalPad)
                        .focused($fieldFocused)
                }
                // Amounts keep the currency they were typed in; this says which, for every amount
                // on the copy (a sale recorded later is typed in it too).
                Picker("Amounts in", selection: $amountCurrency) {
                    ForEach(Currency.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Acquired on", isOn: $hasAcquiredDate)
                if hasAcquiredDate {
                    DatePicker("Date", selection: $acquiredAt, displayedComponents: .date)
                }
                // Every text field joins the same focus, or the keyboard toolbar's Done has
                // nothing to clear and the keyboard stays up (a Form gives no tap-outside).
                TextField("Acquired from (shop, show, trade…)", text: $acquiredFrom)
                    .focused($fieldFocused)
            }
            if grade != nil {
                Section {
                    Picker("Graded by", selection: $grader) {
                        ForEach(GradingCompany.allCases) { Text($0.label).tag($0) }
                    }
                    TextField("Grader's label (e.g. 9.5, Pristine 10)", text: $gradeLabel)
                        .focused($fieldFocused)
                    TextField("Cert number", text: $certNumber)
                        .focused($fieldFocused)
                } header: {
                    Text("Slab")
                } footer: {
                    if !hidesPrices, let note = slabNote {
                        Text(note)
                    }
                }
            }
            if !places.isEmpty {
                Section {
                    Picker("Where it is", selection: $placeId) {
                        Text("Not recorded").tag("")
                        ForEach(places) { Text($0.name).tag($0.id) }
                    }
                    // Moved to a place with fewer spots: start from its first one.
                    .onChange(of: placeId) { old, _ in
                        if !old.isEmpty, let place = selectedPlace, place.kind.hasPockets, pocket > place.perPage { pocket = 1 }
                    }
                    if let place = selectedPlace, place.kind.hasPockets, qty == 1 {
                        Toggle("In a specific \(place.spotWord)", isOn: $inPocket)
                        if inPocket, place.isCase {
                            let shape = place.shape ?? .default
                            Stepper("Column \((pocket - 1) % shape.cols + 1)", value: spotSide(shape, isRow: false), in: 1...shape.cols)
                            Stepper("Row \((pocket - 1) / shape.cols + 1)", value: spotSide(shape, isRow: true), in: 1...shape.rows)
                        } else if inPocket {
                            Stepper("Page \(page)", value: $page, in: 1...500)
                            Stepper("Pocket \(pocket) \(pocketPosition(place))", value: $pocket,
                                    in: 1...max(1, (place.shape ?? .default).rows * (place.shape ?? .default).cols))
                        }
                    }
                } footer: {
                    if let place = selectedPlace, place.kind.hasPockets, qty > 1 {
                        Text("A \(place.spotWord) holds one card. Split this stack to file each copy in its own \(place.spotWord).")
                    }
                }
            }
            Section {
                TagPickerRow(label: "Tags", known: collection?.usedTags ?? [], selected: $tags,
                             footer: "Tags are only for you. Links and pages you share never show them.")
            }
            Section("Story") {
                TextField("Where it came from, why it matters…", text: $note, axis: .vertical)
                    .lineLimit(2...6)
                    .focused($fieldFocused)
                if let existing, qty == 1 {
                    NavigationLink {
                        CopyHistoryView(entryId: existing.id, cardName: card.name)
                    } label: {
                        Label("History", systemImage: "clock.arrow.circlepath")
                    }
                }
            }
            if let stored, stored.qty == 1, CopyPublishing.idsEnabled || stored.copyId != nil {
                copyIDSection(stored)
            }
            Section {
                Toggle("Available to trade", isOn: $forTrade)
            } footer: {
                Text("Collects this copy in your trade list, which you can share as a link or print as a sheet.")
            }
            EntryPhotosSection(entryId: entryId, photos: $photos, request: $photoRequest)
            EntryCenteringSection(entryId: entryId, photos: $photos, centering: $centering,
                                  request: $photoRequest, editing: $editingCentering)
            // A visible row rather than a second toolbar item or a long-press on Save: printing
            // the sticker for the card you just filed is the next physical step, and a verb you
            // have to already know about is one nobody finds. Offered on edits too — the QR
            // encodes printing and condition, so changing either makes the old sticker wrong.
            Section {
                Button { save(thenPrintLabel: true) } label: {
                    Label("Save & print label", systemImage: "qrcode")
                }
            }
            // ⚠️ **Removing a card was only reachable by swiping its row.** The first user asked
            // "how do I delete a card" (2026-08-12) — after #152 taught her that tapping a card
            // opens this form. We fixed EDIT's discoverability and left DELETE where edit used to
            // be, so the one screen she now knows how to reach couldn't do it. Same defect class,
            // one door over.
            //
            // Only for an entry that exists, and only where the caller can actually delete it —
            // the add sheet has nothing to remove.
            if let existing, onDelete != nil {
                Section {
                    Button(role: .destructive) { confirmingRemove = true } label: {
                        Label("Remove from tin", systemImage: "trash")
                    }
                } footer: {
                    // `deleteEntry` raises a 6-second undo toast, so say so rather than making
                    // the dialog carry all the reassurance.
                    Text(existing.qty > 1
                         ? "Removes all \(existing.qty) copies on this row. You can undo straight after."
                         : "You can undo straight after.")
                }
            }
        }
        // ⚠️ On the Form, NOT on the section above. Attached to the Section this presented and
        // instantly dismissed itself, closing the whole entry sheet with it (device, 2026-08-10).
        .photoCapture(entryId: entryId, photos: $photos, request: $photoRequest)
        // ⚠️ On the Form, NOT on the section that opens it — same rule as the line above. A
        // `.sheet` inside a `Section` presented and then closed itself on the next re-render.
        .centeringEditor(entryId: entryId, photos: photos, centering: $centering,
                         isPresented: $editingCentering)
        .navigationTitle(existing == nil ? "Save to tin" : "Edit entry")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    if isDirty { confirmingDiscard = true } else { dismiss() }
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { fieldFocused = false }
            }
        }
        .interactiveDismissDisabled(isDirty)
        .confirmationDialog("Discard what you've entered?", isPresented: $confirmingDiscard,
                            titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        // A dialog here, unlike the swipe path — that one's reveal-then-tap IS its confirmation
        // (see `GroupPagerView`), while this is a single tap on a row in a form.
        .confirmationDialog("Remove this card from your tin?", isPresented: $confirmingRemove,
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                guard let existing, let onDelete else { return }
                // Dismiss FIRST, then delete: the undo toast lives at the tab's NavigationStack,
                // so raising it while this sheet is still up would put it behind the sheet — the
                // same trap `confirmAfterDismiss` exists for.
                dismiss()
                Task { await onDelete(existing) }
            }
            Button("Cancel", role: .cancel) {}
        }
        // ⚠️ ONCE. `onAppear` fires again every time something presented over this form goes
        // away — the camera cover, the photo picker, the discard dialog — and `populate()` resets
        // every field to what's persisted. A photo taken and saved to disk was wiped from `photos`
        // on the way back ("upload photo, nothing happened", device 2026-08-10), and for a NEW
        // entry `entryId` was re-minted too, orphaning the file that had just been written under
        // the old id. Everything else typed before opening the camera was silently reverted the
        // same way; the photo is just what made it visible.
        .onAppear {
            PhotoDiag.record("onAppear", populated ? "already populated — skipped" : "populating")
            if !populated { populated = true; populate() }
        }
    }

    /// Which price values the slab as the form now stands: its grader's own, PSA's, or raw Near
    /// Mint when there is none (COPIES.md §3).
    private var slabNote: String? {
        guard let grade else { return nil }
        var probe = CollectionEntry(id: "", cardId: card.id, groupId: "", qty: 1, condition: nil,
                                    grade: grade.rawValue, pricePaid: nil, acquiredAt: nil,
                                    acquiredFrom: nil, addedAt: Date(), variant: variant.rawValue)
        probe.grader = grader == .psa ? nil : grader.rawValue
        probe.gradeLabel = gradeLabel.isEmpty ? nil : gradeLabel
        probe.language = language.stored
        return probe.slabPriceNote(price, psaWhole: true)
    }

    /// The finishes the catalog's `price_by_variant` actually names for this card — a card never
    /// sold as 1st Edition shouldn't offer it. No variant rows at all ⇒ the full list (no data ≠
    /// doesn't exist; minimal tiers). Unlike `validVariants` this does NOT fold in a current
    /// selection, so callers can tell whether a given finish is genuinely offered.
    ///
    /// The catalog names PRINT RUNS now, not only finishes — "Cosmos Holo", "World Championship
    /// Decks 2004". Those are offered as themselves; the four finishes still come first and in
    /// their canonical order, so the picker an ordinary card shows is exactly what it was.
    static func offeredVariants(catalog: [VariantPrice]) -> [CardVariant] {
        let named = catalog.compactMap { CardVariant(rawValue: $0.printing) }
        var backed = CardVariant.allCases.filter(named.contains)
        for v in named where !CardVariant.allCases.contains(v) && !backed.contains(v) { backed.append(v) }
        return backed.isEmpty ? CardVariant.allCases : backed
    }

    /// Printings the picker offers: the offered finishes plus the saved/selected finish, so
    /// editing never silently rewrites what the user recorded even if the catalog no longer
    /// names it.
    static func validVariants(catalog: [VariantPrice], current: CardVariant?) -> [CardVariant] {
        let offered = offeredVariants(catalog: catalog)
        guard let current, !offered.contains(current) else { return offered }
        return offered + [current]
    }

    /// "Reverse Holo · $140" when that printing is priced, else just the finish name.
    private func variantLabel(_ v: CardVariant) -> String {
        if let usd = v.price(in: variants), !hidesPrices {
            return "\(v.label) · " + MoneyContext.current.usdText(usd)
        }
        return v.label
    }

    /// "DMG · $12" when that condition is priced — preferring the SELECTED printing's matrix
    /// cell over the card-level condition price — else just the condition name.
    private func conditionLabel(_ c: CardCondition) -> String {
        let usd = matrix.first { $0.condition == c.catalog && variant.matches(printing: $0.printing) }?.usd
            ?? conditions.first { $0.condition == c.catalog }?.usd
        if let usd, !hidesPrices { return "\(c.rawValue) · " + MoneyContext.current.usdText(usd) }
        return c.rawValue
    }

    /// The owner's ID for this card and whether its record is public (COPIES.md §4, Tomas
    /// 2026-12-23: "Only if I publish it"). Acts immediately, like a switch in Settings — it is
    /// not part of the form's Save, because it talks to the network.
    @ViewBuilder private func copyIDSection(_ e: CollectionEntry) -> some View {
        Section {
            if let id = e.copyId {
                LabeledContent("Copy ID", value: id)
                Toggle(isOn: Binding(
                    get: { e.copyLink?.isPublished == true },
                    set: { on in
                        // On goes through the preview first: nothing is uploaded until the owner
                        // has seen the page and pressed Publish. Off takes it down at once.
                        if on { previewing = collection?.previewRecord(e).map(PreviewedRecord.init) ; return }
                        publishing = true
                        Task {
                            await collection?.unpublishCopy(e)
                            publishing = false
                        }
                    })) {
                    HStack {
                        Text("Publish this card's record")
                        if publishing { ProgressView() }
                    }
                }
                .disabled(publishing)
                if e.copyLink?.isPublished == true {
                    Button("See the public page") { previewing = collection?.previewRecord(e).map(PreviewedRecord.init) }
                }
            } else {
                Button("Give this card an ID") {
                    Task { _ = await collection?.issueCopyIDs([e]) }
                }
            }
        } header: {
            Text("Copy ID")
        } footer: {
            Text(e.copyLink?.isPublished == true
                 ? "Anyone who scans this card's label sees its name, set, printing, your condition, grade, grader, cert, when and how you got it, and its grading and condition history. Never where it's kept, what you paid, who from, or your notes. Turn off to take it down; the label goes back to the ordinary card page."
                 : "Off: scanning this card's label shows the ordinary card page. Turn on to see the page first, then publish it for anyone holding the label. Labels you've already printed start showing it — no reprint.")
        }
        .sheet(item: $previewing) { p in
            PublishPreviewSheet(record: p.record, alreadyPublished: e.copyLink?.isPublished == true) {
                publishing = true
                // Publish the copy as stored now, not the one this section was drawn with.
                if let current = collection?.allEntries.first(where: { $0.id == e.id }) {
                    await collection?.publishCopy(current)
                }
                publishing = false
            }
        }
    }

    /// "(row 2, col 1)" for the pocket stepper — people count pockets by where they sit.
    private func pocketPosition(_ place: Place) -> String {
        let cols = (place.shape ?? .default).cols
        return "· row \((pocket - 1) / cols + 1), col \((pocket - 1) % cols + 1)"
    }

    /// A display case is one page, so its spot is set by column and row rather than counted.
    private func spotSide(_ shape: BinderShape, isRow: Bool) -> Binding<Int> {
        Binding(
            get: { isRow ? (pocket - 1) / shape.cols + 1 : (pocket - 1) % shape.cols + 1 },
            set: { new in
                let row = isRow ? new - 1 : (pocket - 1) / shape.cols
                let col = isRow ? (pocket - 1) % shape.cols : new - 1
                pocket = row * shape.cols + col + 1
            })
    }

    private func populate() {
        entryId = existing?.id ?? UUID().uuidString
        photos = existing?.photos ?? EntryPhotos()
        centering = existing?.centering
        if let existing {
            groupId = existing.groupId
            qty = existing.qty
            condition = existing.condition.flatMap(CardCondition.init(rawValue:)) ?? .nm
            variant = existing.variantValue ?? .defaultFor(rarity: card.rarity)
            language = existing.languageValue
            grade = existing.gradeValue
            pricePaidText = existing.pricePaid.map { String($0) } ?? ""
            gradingFeeText = existing.gradingFeeUsd.map { String($0) } ?? ""
            amountCurrency = existing.typingCurrency(display: MoneyContext.current.display)
            hasAcquiredDate = existing.acquiredAt != nil
            acquiredAt = existing.acquiredAt ?? Date()
            acquiredFrom = existing.acquiredFrom ?? ""
            forTrade = existing.isForTrade
            wasForTrade = existing.isForTrade
            acquiredVia = existing.acquiredViaValue
            placeId = existing.place?.placeId ?? ""
            inPocket = existing.place?.pocket != nil
            page = (existing.place?.page ?? 0) + 1
            pocket = (existing.place?.pocket ?? 0) + 1
            grader = existing.graderValue ?? .psa
            gradeLabel = existing.gradeLabel ?? ""
            certNumber = existing.certNumber ?? ""
            note = existing.note ?? ""
            tags = existing.tagNames
        } else {
            // New entries default to the tin itself, matching the scanner — filing behind a
            // divider is a choice, never a requirement.
            groupId = ""
            amountCurrency = MoneyContext.current.display
            variant = .defaultFor(rarity: card.rarity)
            // The rarity heuristic can suggest a finish this card was never sold in — clamp
            // to the offered list so the picker never starts on a hidden option.
            let offered = Self.validVariants(catalog: variants, current: nil)
            if !offered.contains(variant) { variant = offered.first ?? .regular }
        }
        baseline = snapshot
    }

    /// `thenPrintLabel` prints this copy's label once the form is gone — see
    /// `AppModel.printLabelAfterDismiss`. It fires only on a successful save, so a write that
    /// failed doesn't hand you a sticker for a card that isn't in the tin.
    private func save(thenPrintLabel: Bool = false) {
        Task {
            var resolvedGroupId = groupId
            let newName = newGroupName.trimmingCharacters(in: .whitespaces)
            if groups.isEmpty, !newName.isEmpty, let onCreateGroup {
                resolvedGroupId = await onCreateGroup(newName)
                // Group creation failed (already alerted); keep the form open so nothing typed
                // is lost and Save can be retried.
                guard !resolvedGroupId.isEmpty else { return }
            }
            // Start from the copy AS STORED NOW, not as it was when the form opened: the history
            // screen pushed from this form writes events straight to the model, and a fresh
            // `CollectionEntry` here would silently drop every field the form doesn't show —
            // place, cert, copy ID, history, the published record link.
            let base = collection?.allEntries.first { $0.id == entryId } ?? existing
            var entry = CollectionEntry(
                id: entryId,
                cardId: card.id,
                groupId: resolvedGroupId,
                qty: qty,
                condition: condition.rawValue,
                grade: grade?.rawValue,
                pricePaid: Self.parseAmount(pricePaidText),
                gradingFeeUsd: Self.parseAmount(gradingFeeText),
                acquiredAt: hasAcquiredDate ? acquiredAt : nil,
                acquiredFrom: acquiredFrom.isEmpty ? nil : acquiredFrom,
                addedAt: existing?.addedAt ?? Date(),
                variant: variant.rawValue,
                // nil rather than false when off, so an entry that was never marked stays
                // byte-identical to what it was before this field existed.
                forTrade: forTrade ? true : nil,
                // Carried, not rebuilt. This form constructs a FRESH entry from its own state, so
                // any field it doesn't own defaults away — and `CollectionModel.saveEntry` routes
                // a known id to `updateEntry`, a full overwrite. Drop these two and a sold copy
                // silently un-sells itself: the sale record is gone and the card reappears in the
                // tin's totals. Unreachable today (the Gone section offers only "Bring back" and
                // "Delete"), but `saveEntry`'s own comment says "a sold row edited from the Gone
                // section", so the next person to add that affordance would trip a live data-loss
                // bug with a comment reassuring them it was handled.
                soldAt: existing?.soldAt,
                soldFor: existing?.soldFor,
                acquiredVia: acquiredVia?.rawValue,
                // nil rather than an empty set when nothing was taken, so an entry that was
                // never photographed stays byte-identical to what it was before this field
                // existed — the same rule `forTrade` follows above.
                photos: photos.isEmpty ? nil : photos,
                // Same nil-when-absent rule as `photos`: an unmeasured entry stays byte-identical
                // to what it was before this field existed.
                centering: centering)
            entry.language = language.stored
            // Dollars are never written; nor is a currency for a copy with no amount at all.
            entry.currency = entry.hasTypedAmount ? amountCurrency.stored : nil
            if let base {
                entry.copyId = base.copyId
                entry.copyLink = base.copyLink
                entry.events = base.events
                entry.openedFrom = base.openedFrom
            }
            if placeId.isEmpty { entry.place = nil }
            else if inPocket, qty == 1, let place = selectedPlace, place.kind.hasPockets {
                entry.place = PlaceRef(placeId: placeId, page: place.isCase ? 0 : page - 1, pocket: pocket - 1)
            } else { entry.place = PlaceRef(placeId: placeId) }
            if grade != nil {
                // nil for PSA, so a row that was never given a grader stays byte-identical.
                entry.grader = grader == .psa ? nil : grader.rawValue
                entry.gradeLabel = gradeLabel.isEmpty ? nil : gradeLabel
                entry.certNumber = certNumber.isEmpty ? nil : certNumber
            } else {
                entry.certNumber = nil
            }
            let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
            entry.note = trimmedNote.isEmpty ? nil : trimmedNote
            entry.tags = CardTags.make(tags)
            guard await onSave(entry) else { return }
            if entry.copyLink?.isPublished == true, let collection {
                Task { await collection.refreshPublishedCopy(id: entry.id) }
            }
            // Fired here, not via `.sensoryFeedback`: this view is torn down by the next line, and
            // a trigger on a dismissing view never plays.
            Haptics.success()
            dismiss()
            if forTrade, !wasForTrade {
                app?.confirmAfterDismiss("On your trade list", route: .trade)
            }
            if thenPrintLabel {
                app?.printLabelAfterDismiss(
                    LabelPrintRequest(title: card.name, entries: [entry]))
            }
        }
    }

    /// Locale-aware amount parse: "1,234.56" (en) and "1.234,56" (de) both land instead of
    /// being silently dropped — a bare Double() init chokes on any grouping separator.
    static func parseAmount(_ text: String) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        return (try? Double(t, format: .number))
            ?? Double(t.replacingOccurrences(of: ",", with: "."))
    }
}

/// `CopyRecord` for `.sheet(item:)`.
struct PreviewedRecord: Identifiable {
    let record: CopyRecord
    var id: String { record.i }
}
