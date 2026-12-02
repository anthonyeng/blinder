// swiftlint:disable file_length
import CoreML
import os
import Vision

/// A processed frame handed to the item detector. The frame pipeline renders every frame into a
/// fresh pool buffer and never writes to it again, so reading it on the detector's queue is safe
/// (LiveKit reads the very same buffer on its own queue).
nonisolated struct DetectionFrame: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let capturedAt: Date
    /// MobileCLIP runs on fewer frames than YOLO (about 2 vs 5 per second).
    let runClip: Bool
    /// On those slower frames: YOLOE-Blinder, Everyday, and Apple Vision's scene labels and signs.
    /// The frame pipeline's heat ladder switches them off first when the phone warms up, Everyday
    /// before YOLOE (docs/STREAMING.md); YOLO11 and MobileCLIP keep naming things.
    var runOpen = true
    var runEveryday = true
    var runAppleVision = true

    // swiftlint:disable:next unneeded_synthesized_initializer
    init(buffer: CVPixelBuffer, capturedAt: Date, runClip: Bool, runOpen: Bool = true, runEveryday: Bool = true,
         runAppleVision: Bool = true) {
        self.buffer = buffer
        self.capturedAt = capturedAt
        self.runClip = runClip
        self.runOpen = runOpen
        self.runEveryday = runEveryday
        self.runAppleVision = runAppleVision
    }
}

/// Names what is around the user, on the phone (docs/API.md → Item detection):
///
/// - **YOLO11m** (Ultralytics, 8-bit) → the vocabulary's COCO items, on every detection frame,
///   sent as `src: "yolo"` (models/apple-detection: mAP@.5:.95 50.0 on unseen COCO photos; Apple's
///   YOLOv3 had 32.8);
/// - **Everyday** (models/everyday: YOLOv8m from Open Images V7, fine-tuned on 80 everyday classes
///   from Open Images V7 + LVIS: door, door handle, stairs, wallet, key, headphones…) when
///   Everyday.mlmodelc and everyday_labels.json are bundled, on the slower frames, also sent as
///   `src: "yolo"`;
/// - **YOLOE-Blinder** (YOLOE-11m, 8-bit, 1,360 names) on the slower frames, `src: "open"`;
/// - for Everyday's 80 classes, the boxes of the model that owns the class
///   (detector_routing.json, `DetectorRouting`); outside them YOLO11 for its COCO items and YOLOE
///   for the long tail (phone charger, handrail…); see `routedBoxes`;
/// - Apple's **MobileCLIP-S0** image encoder on the whole frame and a 3x3 grid → the current
///   focus items, matched against the precomputed text embeddings (`ClipMatcher`), named for the
///   whole scene: a grid cell is not where the thing is, so it is not drawn as a box;
/// - Apple's built-in **Vision** models (`AppleVision`) → scene labels, and signs read as text
///   with real boxes.
///
/// Runs on its own utility queue, so the camera pipeline never waits for it: the pipeline hands
/// it a frame only when the previous one is done. In the app the models come from `ModelStore`, which
/// loads them in the background at launch (YOLO11 first): each frame uses the models that are ready
/// and skips the others, nothing waits. Without a store (the tests) they load on the first frame. A
/// model that is not bundled is simply left out.
actor ItemDetector { // swiftlint:disable:this type_body_length
    nonisolated let queue = DispatchSerialQueue(label: "edu.blinder.items", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static let yoloModelName = "YOLO11"
    static let everydayModelName = "Everyday"
    static let openModelName = "YOLOE-Blinder"
    static let clipModelName = "MobileCLIPImage"
    static let minimumConfidence: Float = 0.4
    /// Doors from 0.35 (DoorAlertPolicy.Configuration.minConfidence; 12-02: doors were missed at home).
    static let doorConfidence: Float = 0.35

    private let vocabulary: Vocabulary
    private let embeddings: TextEmbeddings?
    private let bundle: Bundle
    /// 0.7 rather than the calibrated 0.4: now that Apple's scene labels name the place,
    /// MobileCLIP only adds the focus items it is sure of (door calibration: 73 % of its names
    /// right instead of 66 %, wrong on 0.2 % of door-free regions instead of 1.1 %). At 0.5 it
    /// still called the demo supermarket an "exit sign".
    private let matcher = ClipMatcher(threshold: 0.7)
    private var loaded = false
    /// The app's models, loaded in the background (nil: load them here on the first frame, as the tests do).
    private let models: ModelStore?
    /// With a store: the models already taken from it (or known to be missing).
    private var adopted: Set<ModelStore.Name> = []
    /// The models this detector uses, in the order the store loads them.
    static let itemModels: [ModelStore.Name] = [.yolo11, .everyday, .yoloe, .clip]
    /// YOLO11, on every detection frame.
    private var yoloRequest: VNCoreMLRequest?
    /// Everyday and its labels → ids, on the slower frames (nil: not bundled, or `everyday: false`).
    private var everydayRequest: VNCoreMLRequest?
    private var everydayLabels: EverydayLabels?
    private let useEveryday: Bool
    private var openRequest: VNCoreMLRequest?
    /// The ids YOLO11 reports (the vocabulary's COCO items).
    private let yoloIDs: Set<String>
    /// Which model owns each of Everyday's classes; nil: every model keeps its boxes.
    nonisolated let routing: DetectorRouting?
    private var clipRequests: [(box: CGRect?, request: VNCoreMLRequest)] = []
    private let sceneRequest = VNClassifyImageRequest()
    private let textRequest: VNRecognizeTextRequest = {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        return request
    }()
    private var focus: [String]
    /// The last slow frame's results (MobileCLIP and Apple Vision names, YOLOE's and Everyday's
    /// boxes): packets in between reuse them for a moment, so names and boxes do not blink between
    /// their runs.
    private var lastClip: (at: Date, items: [DetectionPacket.Item], open: SlowBoxes?, everyday: SlowBoxes?)? // swiftlint:disable:this large_tuple
    private static let clipReuse: TimeInterval = 0.7

    /// A slow detector's boxes and when it ran (nil in `lastClip`: it did not run lately, or is not bundled).
    nonisolated struct SlowBoxes: Equatable {
        let items: [DetectionPacket.Item]
        let ranAt: Date
    }

    /// A slow detector's boxes are carried to the slow frames that skip it (YOLOE runs on every 2nd
    /// one when the phone is warm) until they are this old, so a detector the heat ladder switched
    /// off leaves no stale boxes behind.
    static let slowBoxesMaxAge: TimeInterval = 1.5

    /// `everyday: false` runs as if Everyday were not bundled (YOLO11 + YOLOE exactly as before it);
    /// `routing: nil` as if detector_routing.json were missing.
    /// `models`: take the models from the app's store as they become ready (skipping the others
    /// meanwhile); nil loads them synchronously on the first frame.
    init(vocabulary: Vocabulary = .bundled, embeddings: TextEmbeddings? = .bundled, bundle: Bundle = .main,
         everyday: Bool = true, routing: DetectorRouting? = .bundled(), models: ModelStore? = nil) {
        self.models = models
        self.vocabulary = vocabulary
        self.embeddings = embeddings
        self.bundle = bundle
        useEveryday = everyday
        self.routing = routing
        yoloIDs = vocabulary.yoloIDs
        focus = vocabulary.defaultFocus
    }

    /// The items MobileCLIP scores (from GET /api/vocabulary, every 10 s).
    func setFocus(_ ids: [String]) {
        focus = ids
    }

    var currentFocus: [String] { focus }

    var modelsAvailable: Bool {
        loadIfNeeded()
        return yoloRequest != nil || everydayRequest != nil || !clipRequests.isEmpty
    }

    /// The box detectors that are bundled and loaded.
    var boxModels: Set<BoxModel> {
        loadIfNeeded()
        var models: Set<BoxModel> = []
        if yoloRequest != nil { models.insert(.yolo11) }
        if everydayRequest != nil { models.insert(.everyday) }
        if openRequest != nil { models.insert(.yoloe) }
        return models
    }

    /// Whether YOLOE-Blinder is bundled and loaded.
    var openModelAvailable: Bool {
        loadIfNeeded()
        return openRequest != nil
    }

    func detect(_ frame: DetectionFrame, language: AppLanguage) async -> DetectionResult {
        let started = ContinuousClock.now
        loadIfNeeded()
        let handler = VNImageRequestHandler(cvPixelBuffer: frame.buffer, orientation: .up)
        var yolo: [DetectionPacket.Item]?
        if let yoloRequest {
            yolo = boxItems(yoloRequest, handler, model: "YOLO11", id: vocabulary.id(forYOLOLabel:))
        }

        var ranClip = false
        if frame.runClip {
            ranClip = !clipRequests.isEmpty
            // A slow frame without YOLOE or Everyday keeps its last boxes a little longer (carried).
            var open: SlowBoxes?
            if openRequest != nil {
                open = frame.runOpen
                    ? SlowBoxes(items: openItems(handler), ranAt: frame.capturedAt)
                    : Self.carried(lastClip?.open, to: frame.capturedAt)
            }
            var everyday: SlowBoxes?
            if let everydayRequest, let everydayLabels {
                everyday = frame.runEveryday
                    ? SlowBoxes(items: boxItems(everydayRequest, handler, model: "Everyday", id: everydayLabels.id(forLabel:)),
                                ranAt: frame.capturedAt)
                    : Self.carried(lastClip?.everyday, to: frame.capturedAt)
            }
            lastClip = (frame.capturedAt, slowItems(handler, appleVision: frame.runAppleVision), open, everyday)
        }
        var items: [DetectionPacket.Item]
        if let lastClip, frame.capturedAt.timeIntervalSince(lastClip.at) <= Self.clipReuse {
            items = Self.merged(boxed: Self.routedBoxes(yolo11: yolo, everyday: lastClip.everyday?.items,
                                                        open: lastClip.open?.items, routing: routing, yoloIDs: yoloIDs),
                                slow: lastClip.items)
        } else {
            items = Self.routedBoxes(yolo11: yolo, everyday: nil, open: nil, routing: routing, yoloIDs: yoloIDs)
        }

        let size = CGSize(width: CVPixelBufferGetWidth(frame.buffer), height: CVPixelBufferGetHeight(frame.buffer))
        let milliseconds = (ContinuousClock.now - started) / .milliseconds(1)
        return DetectionResult(
            packet: DetectionPacket(capturedAt: frame.capturedAt, language: language, items: items),
            frameSize: size,
            ranClip: ranClip,
            milliseconds: milliseconds,
            lensSmudge: await lensSmudgeIfDue(frame)
        )
    }

    private var lastLensCheck: Date?

    /// Apple Vision's lens smudge score, about every 10 s (nil otherwise, and where it cannot
    /// run: the simulator has no Neural Engine).
    private func lensSmudgeIfDue(_ frame: DetectionFrame) async -> Float? {
        if let lastLensCheck, frame.capturedAt.timeIntervalSince(lastLensCheck) < LensCheckPolicy.interval {
            return nil
        }
        lastLensCheck = frame.capturedAt
        do {
            return try await DetectLensSmudgeRequest().perform(on: frame.buffer).confidence
        } catch {
            Self.reportOnce("lens smudge", error)
            return nil
        }
    }

    // MARK: - Models

    /// YOLO11's items (labels by COCO name) or Everyday's (by everyday_labels.json), `src: "yolo"`.
    private func boxItems(_ request: VNCoreMLRequest, _ handler: VNImageRequestHandler, model: String,
                          id: (String) -> String?) -> [DetectionPacket.Item] {
        do {
            try handler.perform([request])
        } catch {
            Self.reportOnce(model, error)
            return []
        }
        let observations = request.results as? [VNRecognizedObjectObservation] ?? []
        return observations.compactMap { observation in
            // feat/phone-door-watch: Everyday's doors from 0.35, like the door model (DoorAlertPolicy).
            guard let label = observation.labels.first, let id = id(label.identifier),
                  label.confidence >= (id == "door" ? Self.doorConfidence : Self.minimumConfidence)
            else { return nil }
            return DetectionPacket.Item(id: id, conf: Double(label.confidence),
                                        box: DoorDetector.topLeft(observation.boundingBox), src: .yolo)
        }
        .sorted { $0.conf > $1.conf }
    }

    /// A slow detector's boxes on a slow frame that skipped it: the same boxes while they are
    /// younger than `slowBoxesMaxAge`, else nil.
    static func carried(_ boxes: SlowBoxes?, to time: Date) -> SlowBoxes? {
        guard let boxes, time.timeIntervalSince(boxes.ranAt) <= slowBoxesMaxAge else { return nil }
        return boxes
    }

    /// YOLOE-Blinder's boxes (about twice a second), named by `OpenVocabulary`: a vocabulary id
    /// when the label has one, else the label's snake_case id.
    private func openItems(_ handler: VNImageRequestHandler) -> [DetectionPacket.Item] {
        guard let openRequest else { return [] }
        do {
            try handler.perform([openRequest])
        } catch {
            Self.reportOnce("YOLOE", error)
            return []
        }
        let observations = openRequest.results as? [VNRecognizedObjectObservation] ?? []
        return observations.compactMap { observation in
            guard let label = observation.labels.first, Double(label.confidence) >= Self.openOverrideConfidence else { return nil }
            return DetectionPacket.Item(id: vocabulary.open.id(forLabel: label.identifier), conf: Double(label.confidence),
                                        box: DoorDetector.topLeft(observation.boundingBox), src: .open)
        }
    }

    /// Apple Vision's scene labels and signs, then MobileCLIP's focus items (about twice a second).
    /// `appleVision: false` (a hot phone) runs MobileCLIP only.
    private func slowItems(_ handler: VNImageRequestHandler, appleVision: Bool = true) -> [DetectionPacket.Item] {
        guard appleVision else { return clipItems(handler) }
        // Separately, so one that cannot run (no Neural Engine in the simulator) leaves the other.
        var scene: [DetectionPacket.Item] = []
        do {
            try handler.perform([sceneRequest])
            scene = AppleVision.sceneItems(sceneRequest.results ?? [], vocabulary: vocabulary)
        } catch {
            Self.reportOnce("scene", error)
        }
        var signs: [DetectionPacket.Item] = []
        do {
            try handler.perform([textRequest])
            let shopping = !AppleVision.shoppingScenes.isDisjoint(with: scene.map(\.id))
            signs = AppleVision.signItems(AppleVision.textLines(textRequest.results ?? []), shopping: shopping)
        } catch {
            Self.reportOnce("text", error)
        }
        // MobileCLIP only adds focus items Apple did not already name.
        let named = Set(scene.map(\.id))
        let clip = clipItems(handler).filter { !named.contains($0.id) }
        return signs + scene + clip
    }

    private static let reported = OSAllocatedUnfairLock(initialState: Set<String>())

    private static func reportOnce(_ what: String, _ error: any Error) {
        guard reported.withLock({ $0.insert(what).inserted }) else { return }
        Log.pipeline.error("Item detection: \(what, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
    }

    /// At most this many boxes from the detectors together.
    static let maxBoxes = 12
    /// Two boxes this alike are one object (YOLOE's per-class NMS can name one thing twice:
    /// "door" and "garage door"; YOLO11's "tv" and Everyday's "computer monitor" on one screen).
    static let sameObjectIoU: CGFloat = 0.7

    /// A YOLOE box and a YOLO11 or Everyday box this alike are one object: boxes from two models
    /// for the same thing rarely reach 0.7.
    static let crossModelIoU: CGFloat = 0.5
    /// YOLOE's specific name replaces YOLO11's or Everyday's on the same object from this score on,
    /// for a long-tail name (YOLO11's confident wrong name used to win: "cell phone" 0.83 over
    /// YOLOE's right "wallet" 0.35).
    static let openOverrideConfidence = 0.3
    /// A YOLOE box with no other box under it needs this score.
    static let openAloneConfidence = 0.4

    /// The boxes of the three detectors, `nil` for one whose boxes are not in hand (not bundled;
    /// Everyday and YOLOE: not run lately, e.g. switched off by the heat ladder):
    /// - no Everyday boxes: YOLO11 and YOLOE exactly as before Everyday (`mergedOpen` with YOLO11's
    ///   COCO ids);
    /// - no routing table: every detector keeps what it reports (YOLOE from 0.4), then the dedupe;
    /// - else, for Everyday's 80 classes (and the ids `routing` aliases to them), only the boxes of
    ///   the class's owner stay (a YOLOE owned class from 0.4, like the others); an owner whose boxes
    ///   are not in hand gives its classes to Everyday. Outside them, today's rules: YOLO11's boxes
    ///   for its COCO items, YOLOE for the long tail through `mergedOpen` (its name on a YOLO11 or
    ///   Everyday box of the same object, or a box of its own). Then the dedupe: best first, a box
    ///   overlapping a kept one with IoU ≥ 0.7 is dropped when the two come from different models
    ///   (or both from YOLOE); at most `maxBoxes`.
    static func routedBoxes(yolo11: [DetectionPacket.Item]?, everyday: [DetectionPacket.Item]?,
                            open: [DetectionPacket.Item]?, routing: DetectorRouting?, yoloIDs: Set<String>,
                            maxBoxes: Int = maxBoxes) -> [DetectionPacket.Item] {
        guard let everyday else {
            return mergedOpen(main: yolo11 ?? [], open: open ?? [], mainIDs: yoloIDs, maxBoxes: maxBoxes)
        }
        let yolo11Boxes = (yolo11 ?? []).map { Tagged(item: $0, model: .yolo11) }
        let everydayBoxes = everyday.map { Tagged(item: $0, model: .everyday) }
        guard let routing else {
            let openBoxes = (open ?? []).filter { $0.conf >= openAloneConfidence }.map { Tagged(item: $0, model: .yoloe) }
            return deduped(yolo11Boxes + everydayBoxes + openBoxes, maxBoxes: maxBoxes)
        }
        let inHand: Set<BoxModel> = Set([.everyday] + (yolo11 == nil ? [] : [.yolo11]) + (open == nil ? [] : [.yoloe]))
        /// The model whose boxes stay for this id; nil outside the routed classes.
        func owner(_ id: String) -> BoxModel? {
            routing.owner(of: id).map { inHand.contains($0) ? $0 : .everyday }
        }
        let main = (yolo11Boxes + everydayBoxes).filter { box in owner(box.item.id).map { $0 == box.model } ?? true }
        // YOLOE's boxes for the classes it owns are boxes like the others; the rest go through
        // combinedOpen with every routed id (and YOLO11's COCO ids) as `mainIDs`: a long-tail name
        // can go on the same object's box or stand alone; another model's class only keeps YOLOE
        // from renaming that object, as a YOLO11 class did before.
        // YOLOE's own classes (wallet, key, towel…) go through combinedOpen too, so its specific name
        // still goes on the same object's YOLO11/Everyday box ("wallet" 0.35 over YOLO11's wrong
        // "cell phone" 0.83, the 12-01 fix): they are left out of `mainIDs`.
        let ownedByYOLOE = Set(routing.routedIDs.filter { owner($0) == .yoloe })
        let combined = combinedOpen(main: main, open: open ?? [],
                                    mainIDs: yoloIDs.union(routing.routedIDs).subtracting(ownedByYOLOE))
        return deduped(combined, maxBoxes: maxBoxes)
    }

    /// A box and the detector it came from (YOLO11 and Everyday are both `src: "yolo"`).
    nonisolated struct Tagged {
        let item: DetectionPacket.Item
        let model: BoxModel
    }

    /// YOLO11's boxes and YOLOE-Blinder's (the phone before Everyday); `mainIDs` are YOLO11's own
    /// classes:
    /// 1. for each YOLO11 box, the YOLOE boxes on the same object (IoU ≥ 0.5) leave the pool; if the
    ///    best of them names something else (not one of `mainIDs`, which YOLO11 knows better:
    ///    mAP@.5:.95 50.0 vs YOLOE's 36.1 on COCO) with a score ≥ 0.3, its name and score go out on
    ///    YOLO11's box (src "open"); otherwise YOLO11's item stays;
    /// 2. the YOLOE boxes left alone: not one of `mainIDs`, score ≥ 0.4;
    /// 3. best first, a box that overlaps a kept one with IoU ≥ 0.7 (either from YOLOE) is a
    ///    duplicate (YOLOE's per-class NMS can name one thing twice); two YOLO11 boxes stay;
    /// 4. at most `maxBoxes` boxes, the highest scores.
    static func mergedOpen(main: [DetectionPacket.Item], open: [DetectionPacket.Item], mainIDs: Set<String>,
                           maxBoxes: Int = maxBoxes) -> [DetectionPacket.Item] {
        deduped(combinedOpen(main: main.map { Tagged(item: $0, model: .yolo11) }, open: open, mainIDs: mainIDs),
                maxBoxes: maxBoxes)
    }

    /// Steps 1 and 2 of `mergedOpen`, for YOLO11's and Everyday's boxes.
    private static func combinedOpen(main: [Tagged], open: [DetectionPacket.Item], mainIDs: Set<String>) -> [Tagged] {
        var pool = open
        var combined: [Tagged] = []
        for box in main {
            let overlapping = pool.indices.filter { iou(pool[$0].box, box.item.box) >= crossModelIoU }
            let best = overlapping.map { pool[$0] }.max { $0.conf < $1.conf }
            pool = pool.indices.filter { !overlapping.contains($0) }.map { pool[$0] }
            if let best, best.id != box.item.id, !mainIDs.contains(best.id), best.conf >= openOverrideConfidence {
                combined.append(Tagged(item: DetectionPacket.Item(id: best.id, conf: best.conf, box: box.item.box, src: .open),
                                       model: .yoloe))
            } else {
                combined.append(box)
            }
        }
        return combined + pool.filter { !mainIDs.contains($0.id) && $0.conf >= openAloneConfidence }
            .map { Tagged(item: $0, model: .yoloe) }
    }

    /// Best first; a box overlapping a kept one with IoU ≥ 0.7 is dropped when the two come from
    /// different detectors or both from YOLOE (two YOLO11 boxes, or two Everyday boxes, stay: their
    /// own NMS already chose them); at most `maxBoxes`.
    private static func deduped(_ boxes: [Tagged], maxBoxes: Int) -> [DetectionPacket.Item] {
        let candidates = boxes.enumerated().sorted { lhs, rhs in
            lhs.element.item.conf != rhs.element.item.conf
                ? lhs.element.item.conf > rhs.element.item.conf : lhs.offset < rhs.offset
        }.map(\.element)
        var kept: [Tagged] = []
        for box in candidates where kept.count < maxBoxes {
            let duplicate = kept.contains { other in
                (box.model != other.model || box.model == .yoloe) && iou(box.item.box, other.item.box) >= sameObjectIoU
            }
            if !duplicate { kept.append(box) }
        }
        return kept.map(\.item)
    }

    static func iou(_ lhs: CGRect?, _ rhs: CGRect?) -> CGFloat {
        guard let lhs, let rhs else { return 0 }
        let overlap = lhs.intersection(rhs)
        guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { return 0 }
        let shared = overlap.width * overlap.height
        let union = lhs.width * lhs.height + rhs.width * rhs.height - shared
        return union > 0 ? shared / union : 0
    }

    /// The boxes, then the slower names; a name without a box is dropped when the same item
    /// already has a box.
    static func merged(boxed: [DetectionPacket.Item], slow: [DetectionPacket.Item]) -> [DetectionPacket.Item] {
        let all = boxed + slow
        let withBox = Set(all.filter { $0.box != nil }.map(\.id))
        return all.filter { $0.box != nil || !withBox.contains($0.id) }
    }

    private func clipItems(_ handler: VNImageRequestHandler) -> [DetectionPacket.Item] {
        guard !clipRequests.isEmpty, let embeddings,
              (try? handler.perform(clipRequests.map(\.request))) != nil else { return [] }
        let regions: [(box: CGRect?, embedding: [Float])] = clipRequests.compactMap { region in
            guard let observation = region.request.results?.first as? VNCoreMLFeatureValueObservation,
                  let array = observation.featureValue.multiArrayValue
            else { return nil }
            return (region.box, Self.normalized(array))
        }
        // One whole-scene name per item, at its best region's probability.
        var best: [String: Float] = [:]
        for match in matcher.matches(regions: regions, focus: focus, embeddings: embeddings) {
            best[match.id] = max(best[match.id] ?? 0, match.probability)
        }
        return best.sorted { $0.value > $1.value }.map { id, probability in
            DetectionPacket.Item(id: id, conf: Double(probability), box: nil, src: .clip)
        }
    }

    private func loadIfNeeded() {
        if let models {
            adoptReadyModels(from: models)
            return
        }
        guard !loaded else { return }
        loaded = true
        for name in Self.itemModels where wants(name) {
            if let model = Self.loadModel(named: name.rawValue, bundle: bundle) {
                adopt(name, model)
            }
        }
        logModels()
    }

    /// Takes the models that finished loading in the store since the last frame. Cheap: a lock and
    /// a dictionary look-up per model still missing, nothing at all once all of them are in.
    private func adoptReadyModels(from models: ModelStore) {
        guard adopted.count < Self.itemModels.count else { return }
        var changed = false
        for name in Self.itemModels where !adopted.contains(name) {
            switch models.status(name) {
            case .ready:
                adopted.insert(name)
                guard wants(name), let loaded = models.model(name) else { continue }
                do {
                    adopt(name, try VNCoreMLModel(for: loaded.model))
                    changed = true
                } catch {
                    Log.pipeline.error("\(name.rawValue, privacy: .public) could not be used: \(error.localizedDescription, privacy: .public)")
                }
            case .unavailable:
                adopted.insert(name)
            case .notLoaded, .loading:
                continue
            }
        }
        if changed { logModels() }
    }

    /// Everyday only with its labels (and unless left out), MobileCLIP only with the text embeddings.
    private func wants(_ name: ModelStore.Name) -> Bool {
        switch name {
        case .everyday: useEveryday && Self.everydayLabels(in: bundle) != nil
        case .clip: embeddings != nil
        case .yolo11, .yoloe: true
        case .door, .depth: false
        }
    }

    private func adopt(_ name: ModelStore.Name, _ model: VNCoreMLModel) {
        switch name {
        case .yolo11:
            yoloRequest = Self.boxRequest(model)
        case .everyday:
            guard let labels = Self.everydayLabels(in: bundle) else { return }
            everydayRequest = Self.boxRequest(model)
            everydayLabels = labels
        case .yoloe:
            // Required inputs here too: IoU 0.45 like YOLO11, but confidence 0.3, so a specific
            // name can replace YOLO11's on the same object (combinedOpen).
            model.featureProvider = try? MLDictionaryFeatureProvider(dictionary: [
                "iouThreshold": 0.45, "confidenceThreshold": Self.openOverrideConfidence,
            ])
            let request = VNCoreMLRequest(model: model)
            request.imageCropAndScaleOption = .scaleFill
            openRequest = request
        case .clip:
            clipRequests = ClipRegions.all.map { box in
                let request = VNCoreMLRequest(model: model)
                request.imageCropAndScaleOption = .scaleFill // each region stretched to 256 x 256
                request.regionOfInterest = ClipRegions.visionRegion(for: box)
                return (box, request)
            }
        case .door, .depth:
            break
        }
    }

    private func logModels() {
        // swiftlint:disable:next line_length
        Log.pipeline.info("Item detection: YOLO11 \(self.yoloRequest != nil), Everyday \(self.everydayRequest != nil), YOLOE \(self.openRequest != nil), routing \(self.routing != nil), MobileCLIP \(!self.clipRequests.isEmpty)")
    }

    /// Everyday's and YOLO11's exports both end in NMS whose thresholds are REQUIRED inputs (without
    /// them Core ML would use its own IoU 0.7 / confidence 0.25); Vision passes them along.
    private static func boxRequest(_ model: VNCoreMLModel) -> VNCoreMLRequest {
        model.featureProvider = try? MLDictionaryFeatureProvider(dictionary: [
            "iouThreshold": 0.45, "confidenceThreshold": Double(minimumConfidence),
        ])
        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .scaleFill
        return request
    }

    private static func everydayLabels(in bundle: Bundle) -> EverydayLabels? {
        guard let labels = EverydayLabels.bundled(in: bundle) else {
            Log.pipeline.notice("everyday_labels.json is not bundled: YOLO11 and YOLOE only")
            return nil
        }
        return labels
    }

    private static func loadModel(named name: String, bundle: Bundle) -> VNCoreMLModel? {
        guard let url = bundle.url(forResource: name, withExtension: "mlmodelc") else {
            Log.pipeline.notice("\(name, privacy: .public) is not bundled: that part of item detection is off")
            return nil
        }
        do {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .all // the Neural Engine when it can
            return try VNCoreMLModel(for: MLModel(contentsOf: url, configuration: configuration))
        } catch {
            Log.pipeline.error("\(name, privacy: .public) failed to load: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The embedding as an L2-normalized Float array (the text embeddings are normalized too).
    static func normalized(_ array: MLMultiArray) -> [Float] {
        var values = (0..<array.count).map { array[$0].floatValue }
        let norm = values.reduce(0) { $0 + $1 * $1 }.squareRoot()
        if norm > 0 {
            values = values.map { $0 / norm }
        }
        return values
    }
}
