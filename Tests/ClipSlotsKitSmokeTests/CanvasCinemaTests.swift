import Foundation
import AppKit
import ClipSlotsKit

func runCanvasCinemaTests(_ t: TestRunner) {
    testLibTVFilmDirection(t)
    typealias Optics = CanvasCinemaOptics
    let expectedBodies = ["arri_alexa_35","arri_alexa_mini_lf","red_v_raptor_8k","sony_venice_2",
                          "panavision_dxl2","imax_70mm","kodak_35mm_5219","arriflex_416_16mm",
                          "panavision_panaflex","sony_fx6","leica_sl2s","hasselblad_x2d"]
    let expectedLenses = ["cooke_anamorphic_i","arri_master_anamorphic","panavision_c_series",
                         "zeiss_supreme_prime","leica_summilux_c","atlas_orion_anamorphic",
                         "canon_k35_vintage","cooke_s4i","panavision_primo_70","helios_44_2",
                         "laowa_24mm_probe","arri_signature_prime"]
    t.equal(Optics.Body.allCases.map(\.portraitID), expectedBodies, "12 bodies match observed catalogue order")
    t.equal(Optics.Lens.allCases.map(\.rawValue), expectedLenses, "12 lenses match observed catalogue order")
    let defaults = Optics.laperDefaults
    t.check(defaults.body == .alexa35 && defaults.lens == .warm &&
            defaults.focalLength == .mm35 && defaults.aperture == .f28, "Laper modal reset matches the four packaged defaults")
    t.equal(defaults.focalChoices.map(\.rawValue), [14,18,24,28,35,50,65,85,100,135,200],
            "all 11 Laper focal positions are in source order")
    t.equal(defaults.apertureChoices.map(defaults.stopTitle),
            ["f/1.2","f/1.4","f/2.0","f/2.8","f/4.0","f/5.6","f/8.0","f/11","f/16"],
            "all nine Laper f-stops match their displayed text")
    var independent = defaults
    independent.selectFocal(.mm85)
    independent.aperture = .f12
    independent.selectLens(.probe)
    t.check(independent.focalLength == .mm85 && independent.aperture == .f12 &&
            independent.applying(to: "人物").contains("f/1.2"),
            "the Laper picker leaves independent guidance values intact, including f-stop units")
    let saved = (try? JSONEncoder().encode(independent)).flatMap { try? JSONDecoder().decode(Optics.self, from: $0) }
    t.equal(saved, independent, "saved Laper rig retains its catalog semantics across a round trip")
    for id in expectedBodies + expectedLenses {
        t.check(Optics.equipmentPortraitURL(id).flatMap { NSImage(contentsOf: $0) }?.size == NSSize(width: 480, height: 360),
                "\(id) has a real bundled portrait")
    }
    for (old, new) in [("clean", Optics.Lens.clean),("warm", .warm),("anamorphic", .anamorphic),("vintage", .vintage)] {
        let decoded = try? JSONDecoder().decode(Optics.self, from: Data("{\"body\":\"alexa65\",\"lens\":\"\(old)\",\"focalLength\":125,\"aperture\":\"1.4\"}".utf8))
        t.check(decoded?.body == .alexa65 && decoded?.lens == new && decoded?.focalLength == .mm125 &&
                decoded?.aperture == .f14 && decoded?.isHistoricalCombination == true, "legacy \(old) migrates without losing values")
        if let decoded {
            let roundtrip = try? JSONDecoder().decode(Optics.self, from: JSONEncoder().encode(decoded))
            t.equal(roundtrip, decoded, "legacy \(old) round-trip")
        }
    }
    t.equal(Optics.Lens.helios.focalLengths, [.mm58], "Helios is fixed 58mm")
    t.equal(Optics.Lens.probe.stops(at: 24).map(\.value), [14,16,22,32,40], "Probe is f14–40")
    t.check(!Optics.Lens.warm.focalLengths.contains(.mm24) && Optics.Lens.warm.focalLengths.contains(.mm25),
            "S4 has 25mm, not 24")
    t.check(!Optics.Lens.signature.focalLengths.contains(.mm50) &&
            Optics.Lens.signature.focalLengths.contains(.mm47), "Signature uses real focal steps")
    for lens in Optics.Lens.allCases {
        for focal in lens.focalLengths {
            var rig = Optics(focalLength: focal, aperture: .f12)
            rig.selectLens(lens)
            t.check(rig.resolvedAperture.value >= lens.minimumStop(at: focal.rawValue) &&
                    rig.resolvedAperture.value <= lens.maximumStop(at: focal.rawValue),
                    "\(lens.title) \(focal.title) constrains aperture")
        }
    }
    var rig = Optics(body: .miniLF, lens: .clean, focalLength: .mm50, aperture: .f14)
    rig.selectLens(.probe)
    t.check(rig.focalLength == .mm24 && rig.aperture == .f14small, "lens change aligns focal and stop together")
    t.check(rig.applying(to: "Product").contains("f/14"), "photo lens prompt retains f scale")
    rig.selectLens(.warm)
    t.check(rig.applying(to: "Product").contains("T"), "cinema prompt uses T scale")
    let fifty = CanvasCinemaProjection(optics: .init(focalLength: .mm50, aperture: .f2))
    t.check(abs(fifty.gateWidth - 36) < 0.0001 && abs(fifty.gateHeight - 20.25) < 0.0001, "16:9 crops height")
    t.check(abs(fifty.horizontalViewAngle - 38.995) < 0.02, "50mm finite-focus FOV agrees with independent calculation")
    t.check(fifty.circleOfConfusionMM(at: 3) == 0, "focus plane is sharp")
    t.check(abs(fifty.circleOfConfusionMM(at: 6) - 0.2118644) < 0.00001, "6m defocus diameter is 0.211864mm")
    let stopped = CanvasCinemaProjection(optics: .init(focalLength: .mm50, aperture: .f8))
    t.check(abs(stopped.circleOfConfusionMM(at: 6) * 4 - fifty.circleOfConfusionMM(at: 6)) < 0.00001,
            "four times f-number quarters CoC")
    t.check(stopped.depthOfField.near < fifty.depthOfField.near && stopped.depthOfField.far > fifty.depthOfField.far,
            "stopping down expands both DoF boundaries")
    t.check(fifty.circleOfConfusionMM(at: 1.5) > fifty.circleOfConfusionMM(at: 6), "near occluder has its own greater defocus")
    let ana = CanvasCinemaProjection(optics: .init(lens: .masterAnamorphic, focalLength: .mm50))
    t.check(ana.squeeze == 2 && abs(ana.gateWidth - 21.333333) < 0.00001 &&
            abs(ana.gateHeight - 24) < 0.00001, "anamorphic crop and desqueeze keep natural proportions")
    let rendered: Bool = smokeAwait {
        do {
            let root = ProcessInfo.processInfo.environment["CLIPSLOTS_CINEMA_RENDER_OUTPUT"].map { URL(fileURLWithPath: $0) }
            if let root { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
            var timings: [[String: Any]] = []
            let variants: [(String, Optics)] = Optics.Body.allCases.map { ($0.portraitID, Optics(body: $0, focalLength: .mm50, aperture: .f2)) } +
                Optics.Lens.allCases.map { ($0.rawValue, Optics(body: .miniLF, lens: $0)) } +
                [("helios-open", Optics(body: .miniLF, lens: .helios, aperture: .f2)),
                 ("helios-closed", Optics(body: .miniLF, lens: .helios, aperture: .f16))]
            for (name, value) in variants {
                let quick = try await CanvasCinemaRenderer.shared.frame(.init(optics: value, refined: false))
                let result = try await CanvasCinemaRenderer.shared.frame(.init(optics: value))
                guard let tiff = result.image.tiffRepresentation,
                      let bitmap = NSBitmapImageRep(data: tiff),
                      let png = bitmap.representation(using: .png, properties: [:]) else { return false }
                if let root { try png.write(to: root.appendingPathComponent(name + ".png")) }
                timings.append(["name": name, "quickMS": quick.milliseconds, "refinedMS": result.milliseconds])
            }
            let key = CanvasCinemaRenderer.Request(optics: .init(lens: .probe), nearScene: true)
            let near = try await CanvasCinemaRenderer.shared.frame(key)
            let cached = try await CanvasCinemaRenderer.shared.frame(key)
            guard cached.cached else { return false }
            if let root, let tiff = near.image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) {
                try bitmap.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent("probe-near.png"))
                try JSONSerialization.data(withJSONObject: timings, options: [.prettyPrinted, .sortedKeys])
                    .write(to: root.appendingPathComponent("timings.json"))
            }
            let cancellation = Task {
                try await Task.sleep(nanoseconds: 100_000_000)
                return try await CanvasCinemaRenderer.shared.frame(.init(optics: .init()))
            }
            cancellation.cancel()
            do { _ = try await cancellation.value; return false } catch is CancellationError { return true }
        } catch { print("OPTICAL RENDER ERROR: \(error)"); return false }
    }
    t.check(rendered, "all 24 profiles render through Metal; near scene, bounded-cache hit and cancellation work")
    let liveAperture: Bool = smokeAwait {
        do {
            let renderer = CanvasCinemaRenderer.shared
            let wide = try await renderer.frame(.init(optics: .init(focalLength: .mm35, aperture: .f12), scene: .reference))
            let stopped = try await renderer.frame(.init(optics: .init(focalLength: .mm35, aperture: .f16), scene: .reference))
            func detail(_ frame: CanvasCinemaRenderer.Frame, x: ClosedRange<Double>,
                        y: ClosedRange<Double>) -> Double {
                guard let image = frame.image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      image.bitsPerPixel == 32, let bytes = image.dataProvider?.data else { return 0 }
                let data = CFDataGetBytePtr(bytes)!
                let row = image.bytesPerRow
                var detail: Double = 0
                for j in Int(y.lowerBound * Double(image.height))..<Int(y.upperBound * Double(image.height)) {
                    for i in Int(x.lowerBound * Double(image.width))..<Int(x.upperBound * Double(image.width)) {
                        let index = j * row + i * 4 + 1
                        detail += Double(abs(Int(data[index]) - Int(data[index + 4])))
                    }
                }
                return detail
            }
            let openBG = detail(wide, x: 0.06...0.30, y: 0.10...0.66)
            let closedBG = detail(stopped, x: 0.06...0.30, y: 0.10...0.66)
            let openSubject = detail(wide, x: 0.46...0.54, y: 0.17...0.47)
            let closedSubject = detail(stopped, x: 0.46...0.54, y: 0.17...0.47)
            print(String(format: "Reference texture detail: background %.0f → %.0f, subject %.0f → %.0f",
                         openBG, closedBG, openSubject, closedSubject))
            return openBG > 0 && closedBG > openBG * 1.25 &&
                openSubject > 0 && abs(closedSubject - openSubject) < openSubject * 0.01
        } catch { print("REFERENCE RENDER ERROR: \(error)"); return false }
    }
    t.check(liveAperture, "closing the iris resolves the reference background without blurring its focused subject")
}

private func testLibTVFilmDirection(_ t: TestRunner) {
    let image = CanvasNode(pageId: "page", groupId: "film", slot: 1, kind: .image, x: 0, y: 0)
    var video = CanvasNode(pageId: "page", groupId: "film", slot: 2, kind: .video, x: 0, y: 0)
    t.equal(image.cinemaTools(), [.style, .palette, .composition], "normal image has three film tools")
    t.equal(image.cinemaTools(imageCameraSupported: true), [.style, .palette, .composition, .camera],
            "image advertises camera only with model support")
    t.equal(video.cinemaTools(), [.style, .palette, .composition, .rhythm, .camera], "video has all five film tools")
    t.equal(CanvasLibTVCamera.Field.allCases.map { CanvasLibTVCamera.items($0).count }, [9, 10, 7, 3],
            "LibTV's released camera catalogue has nine bodies, ten lenses, seven focal lengths and three stops")
    let cameraItems = CanvasLibTVCamera.Field.allCases.flatMap(CanvasLibTVCamera.items)
    t.check(cameraItems.compactMap(\.image).count == 22 && cameraItems.compactMap(\.image).allSatisfy {
        CanvasCinemaOptics.previewResourceURL("FilmGuide/\($0)") != nil
    }, "every LibTV equipment and aperture image has an offline portrait")
    var camera = CanvasLibTVCamera()
    t.equal(camera.sampleKey, "panavision_dxl2_arri_signature_prime_35mm_f_4", "Auto selects LibTV reference defaults")
    t.check(CanvasLibTVCamera.items(.camera).allSatisfy { body in
        var reference = CanvasLibTVCamera()
        reference[.camera] = body.key
        return reference.sampleKey.flatMap {
            CanvasCinemaOptics.previewResourceURL("FilmGuide/sample-\($0).jpg")
        } != nil
    }, "all nine camera bodies have comparable offline thumbnails")
    camera[.camera] = "imax_film_camera"; camera[.focal] = "14mm"; camera[.aperture] = "f/11"
    t.check(camera.laperDraft.body == .imax && camera.laperDraft.focalLength == .mm14 &&
            camera.laperDraft.aperture == .f11 && camera.laperDraft.lens == .warm,
            "shared LibTV values seed the Laper draft without materializing mismatched models")
    t.equal(camera.sampleKey, "imax_film_camera_arri_signature_prime_14mm_f_11", "camera sample keys use official normalization")
    t.check(camera.sampleKey.flatMap { CanvasCinemaOptics.previewResourceURL("FilmGuide/sample-\($0).jpg") } != nil,
            "the observed IMAX closed aperture has the reference image offline")
    video.libTVCamera = camera
    let file = CanvasCinemaOptics.previewResourceURL("FilmGuide/presets.json")
    guard let file, let bytes = try? Data(contentsOf: file),
          let presets = try? JSONDecoder().decode([CanvasFilmPreset].self, from: bytes) else {
        t.check(false, "local film library can be decoded from the app bundle"); return
    }
    t.check(presets.count == 53 && Set(presets.map(\.id)).count == presets.count && presets.allSatisfy(\.isValid),
            "all 53 reference preset snapshots have unique IDs and valid data")
    let media = presets.flatMap { [$0.cover, $0.preview].compactMap { $0 } }
    t.check(media.count == 62 && media.allSatisfy { CanvasCinemaOptics.previewResourceURL("FilmGuide/\($0)") != nil },
            "all 53 stills and nine local motion previews resolve")
    guard let palette = presets.first(where: { $0.tool == .palette }),
          let beat = presets.first(where: { $0.tool == .rhythm }),
          let style = presets.first(where: { $0.tool == .style }) else { return }
    var guidance = CanvasFilmDirection()
    guidance[.palette] = palette; guidance[.rhythm] = beat; guidance[.style] = style
    video.filmDirection = guidance
    video.filmGuideCollapsed = true
    let roundTrip = (try? JSONEncoder().encode(video)).flatMap { try? JSONDecoder().decode(CanvasNode.self, from: $0) }
    t.equal(roundTrip?.filmDirection, guidance, "node snapshots carry selected guidance through Codable")
    t.equal(roundTrip?.libTVCamera, camera, "LibTV camera fields survive node serialization")
    t.check(roundTrip?.filmGuideCollapsed == true, "collapsed film strip survives reopen")
    var importedImage = image
    importedImage.filmDirection = guidance
    t.check(!importedImage.guidedGenerationPrompt("镜头里的少年").contains("节奏"),
            "video rhythm never leaks into image requests")
    let rewritten = video.guidedGenerationPrompt("镜头里的少年")
    t.check(rewritten.hasPrefix("镜头里的少年\n\n") && rewritten.contains("风格") && rewritten.contains("配色") &&
            rewritten.contains("节奏") && palette.colors?.allSatisfy { rewritten.contains($0) } == true,
            "video prompt keeps original text and carries selected style, swatches and rhythm")
    guidance[.palette] = .init(id: "bad", tool: .palette, name: "Bad", direction: "", colors: ["#xxxxxx"])
    t.equal(guidance[.palette], palette, "invalid color data cannot replace the active preset")
}
