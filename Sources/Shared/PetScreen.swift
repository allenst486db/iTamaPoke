//
// Translated from TamaPoke by Quique Tortosa, MIT licensed:
// https://github.com/socquique/TamaPoke (TamaPoke.ino -- render, onTap,
// drawHeader, drawBars, drawButtons, and the screen layout constants).
// See LICENSE.
//

import SwiftUI

/// Port of the firmware's `render()` + `onTap()` for the idle screen.
///
/// One Canvas and one hit-test, branching on game state exactly as the .ino
/// does, rather than a tree of SwiftUI views. That keeps the port readable
/// against the original and avoids duplicating game state into view state.
///
/// Screens are reached the way upstream reaches them: swipe left for the
/// Pokedex, up for the stat card, down for settings, and hold the creature to
/// be asked about letting it go.

struct PetScreen: View {

    @StateObject private var model = GameModel()
    @Environment(\.scenePhase) private var scenePhase

    /// Mirrors the .ino's file-scope `feedMenuUntil`: a deadline in ms.
    @State private var feedMenuUntil: UInt64 = 0

    /// Mirrors `choiceKind`: which decision dialog (evolve/farewell) is open.
    /// Upstream also has a `choiceUntil` 12s auto-dismiss; dropped here on
    /// purpose -- evolving/leaving the pet is exactly the kind of decision a
    /// player should be able to take their time on, and the silent timeout
    /// was indistinguishable from a broken button: read the dialog for more
    /// than 12s (translating it, hesitating, anything), tap "Evolve", and by
    /// then the dialog had already closed itself with no evolve, no
    /// feedback, nothing -- even with every stat well above the 40
    /// threshold. Tapping anywhere outside the two buttons still closes the
    /// dialog immediately, so walking away without deciding is still fine.
    private enum Choice { case none, evolve, farewell }
    @State private var choice: Choice = .none

    /// Which screen is up. Upstream keeps these as separate `*Open` booleans;
    /// one enum makes the "only one at a time" rule structural.
    private enum Screen { case idle, gallery, card, sack, keyboard, settings, game, battle }
    @State private var screen: Screen = .idle
    /// Where to go back to when the current wild battle closes -- `.card`
    /// when it was launched from the Battle stat page, `.idle` when it came
    /// from the idle-screen wild-encounter prompt. Battle used to always
    /// hard-reset to `.idle`, which dropped you out of the stat card you
    /// were on for no reason (the training-sack minigame already returns to
    /// `.card` correctly; battle just never did).
    @State private var battleReturnScreen: Screen = .idle
    @State private var galleryPage = 0
    /// Which page of the starter picker is showing. Thirteen starters do not
    /// fit on one screen; see renderStarterSelect.
    @State private var starterPage = 0
    /// Dex number of the species in the detail view, 0 for the grid.
    @State private var galleryDetail: Int16 = 0
    /// Which of the detail view's two pages is showing: 0 the portrait (types,
    /// sprite, how it was obtained), 1 the dex entry text. Swipe between them,
    /// tap to leave -- the same split the hardware's own dex detail uses.
    @State private var galleryDetailPage = 0
    /// Stat card page: 0 profile, 1 personality, 2 daily, 3 box, 4 battle,
    /// 5 medals, 6 progress, 7 expedition. Pages 1-3 and 7 are ported from
    /// ShadowEnemyx/TamaPoke ("Expanded") -- see upstream-expanded/README.md.
    @State private var cardPage = 0
    private let cardPageCount = 8
    /// Box page (page 3's own internal pagination, BOX_ROWS-per-page).
    @State private var boxPage = 0
    /// Expedition page's train-item stat-choice modal.
    @State private var expeditionTrainChoiceOpen = false
    /// Small Ball/Catch picker opened by the idle screen's play button.
    @State private var gameMenuOpen = false
    /// Which minigame the `.game` screen is currently showing.
    @State private var gameMode = 0
    /// Pokedex filter: 0 all, 1 raised, 2 caught.
    @State private var galleryFilter = 0

    /// Rename keyboard buffer.
    @State private var nameDraft = ""
    /// Which half of the rename keyboard is showing: A-Z, or the jamo grid.
    @State private var kbKorean = false

    /// "Let it go?" confirmation deadline, upstream's `confirmUntil`.
    @State private var confirmUntil: UInt64 = 0

    /// Where and when the current drag started, for classifying it on release
    /// and for spotting a hold without a competing gesture recogniser.
    @State private var dragStart: CGPoint?
    @State private var dragNow: CGPoint?
    @State private var dragStartAt: UInt64 = 0
    @State private var holdFired = false

    private let ticker = Timer.publish(every: 1.0 / 15.0, on: .main, in: .common).autoconnect()

    /// Bottom-arc buttons: feed / play / light / bath, each with the firmware's
    /// own 16x16 colour icon (upstream's `buttons[]` table).
    private static let buttons: [(x: CGFloat, y: CGFloat, icon: [String])] = [
        (140, 390, TPIcon.food),
        (202, 404, TPIcon.play),
        (264, 404, TPIcon.light),
        (326, 390, TPIcon.clean),
    ]

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                var c = ctx
                let s = min(size.width, size.height) / TP.screen
                c.translateBy(x: (size.width - TP.screen * s) / 2,
                              y: (size.height - TP.screen * s) / 2)
                c.scaleBy(x: s, y: s)
                render(c)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    // Stored already converted to the 466px space, so the hold
                    // check can compare against upstream's own thresholds.
                    .onChanged { v in
                        if dragStart == nil {
                            dragStart = toScreenSpace(v.startLocation, in: geo.size)
                            dragStartAt = model.millis
                            holdFired = false
                        }
                        dragNow = toScreenSpace(v.location, in: geo.size)
                    }
                    .onEnded { v in
                        // `v.startLocation` rather than the cached `dragStart`:
                        // tapping fast enough (repeated taps in a minigame,
                        // say) can start the next gesture's `onChanged` before
                        // this one's `onEnded` has cleared `dragStart`, which
                        // then holds a stale, possibly far-off point from an
                        // *earlier* tap. Classifying against that stale point
                        // could read as a large, swipe-shaped jump and, since
                        // swipeAllowed's "else" always forces onTap(from) with
                        // that same wrong point, register as a tap somewhere
                        // the finger never touched -- including the header's
                        // "back out" strip, which silently exited the game.
                        // `v.startLocation` is this specific gesture's own
                        // recognized start, so it can't carry that staleness.
                        let from = toScreenSpace(v.startLocation, in: geo.size)
                        dragStart = nil
                        dragNow = nil
                        // A fired hold has already acted; upstream swallows the
                        // gesture rather than also treating the release as a tap.
                        if holdFired {
                            holdFired = false
                            return
                        }
                        onGesture(from: from,
                                  to: toScreenSpace(v.location, in: geo.size),
                                  predicted: toScreenSpace(v.predictedEndLocation, in: geo.size))
                    }
            )
        }
        .background(Color(letterboxColor))
        .ignoresSafeArea()
        .onAppear { model.start() }
        .onReceive(ticker) { _ in
            // Frozen while a decision dialog (evolve/farewell) is up. Pet::tick()
            // is a real-time catch-up loop keyed off millis() -- stats keep
            // decaying for as long as the app sits open, dialog or not, which
            // meant a stat sitting just above the evolve threshold when the
            // dialog opened could tick below it in the few seconds it takes to
            // read "Evolve?" and tap the button: the confirm tap would then
            // silently fail against a *now*-too-low stat, even though every bar
            // still looked fine (or clearly full) when the button was pressed.
            // Skipping tick() here doesn't erase that decay, just defers it to
            // resume the instant the dialog closes -- same "time stops" rule
            // Pet::tick() already applies to farewell/evolve ceremonies
            // (`if (ceremony != CER_NONE) return`), extended to cover the
            // decision dialog that precedes them too.
            if choice == .none { model.tick() }
            // Both result cards dismiss themselves, as upstream's do — otherwise
            // the screen sits on the score with no way back.
            if screen == .game, gameMode == 0, model.ball.overUntil != 0, model.millis > model.ball.overUntil {
                screen = .idle
                model.endGames()
            }
            if screen == .game, gameMode == 1, model.catchGame.overUntil != 0,
               model.millis > model.catchGame.overUntil {
                screen = .idle
                model.endGames()
            }
            if screen == .game, gameMode == 2, model.memoGame.overUntil != 0,
               model.millis > model.memoGame.overUntil {
                screen = .idle
                model.endGames()
            }
            if screen == .game, gameMode == 3, model.cleanGame.overUntil != 0,
               model.millis > model.cleanGame.overUntil {
                screen = .idle
                model.endGames()
            }
            if screen == .game, gameMode == 4, model.typeGame.overUntil != 0,
               model.millis > model.typeGame.overUntil {
                screen = .idle
                model.endGames()
            }
            if screen == .sack, model.sack.overUntil != 0, model.millis > model.sack.overUntil {
                screen = .card
                model.endGames()
            }
            // Ported from ShadowEnemyx/TamaPoke ("Expanded") -- see
            // upstream-expanded/README.md. Only rolled while the idle screen
            // is actually the front-most thing, mirroring mainScreenReadyForWild.
            let pet = model.pet
            let idleReady = screen == .idle && !pet.isEgg && !pet.sleeping
                && pet.ceremony == TPCeremony.none && choice == .none
                && model.millis >= confirmUntil && model.millis >= feedMenuUntil
                && !gameMenuOpen && !pet.wantsEvolveButton && !pet.canRunawayNow
                && !pet.wantsFarewellButton
            TPBattle.shared.maybeOfferWildEncounterIfEligible(idleReady)
            checkHold()
        }
        .onChange(of: scenePhase) { _, phase in model.handleScenePhase(phase) }
    }

    /// Upstream fires the release confirmation mid-hold, from inside its touch
    /// handler, rather than through a separate recogniser — and that matters
    /// here: a SwiftUI long-press gesture alongside the drag swallowed every
    /// tap, so the action buttons stopped working entirely.
    private func checkHold() {
        guard !holdFired, screen == .idle,
              let start = dragStart, let now = dragNow,
              model.millis &- dragStartAt > 3000,
              abs(now.x - start.x) < 30, abs(now.y - start.y) < 30
        else { return }

        let pet = model.pet
        let p = start
        guard p.x > 110, p.x < 356, p.y > 95, p.y < 310,   // inPetZone
              !pet.isEgg, pet.ceremony == TPCeremony.none, choice == .none,
              model.millis >= confirmUntil, model.millis >= feedMenuUntil
        else { return }

        confirmUntil = model.millis + 10000
        holdFired = true
    }

    /// Fills the area outside the 466x466 square on a screen taller than it.
    ///
    /// The firmware's panel is round, so it has neither corners nor letterbox
    /// and never needed a colour here. Matching whatever the square paints at
    /// its own edge is what makes the seam invisible: the panel screens are
    /// always `bgDay`, and only the idle scene follows the day/night sky.
    private var letterboxColor: UInt16 {
        if model.pet.awaitingStarter { return UI.bgDay }   // also a panel screen
        switch screen {
        case .idle, .game, .sack, .battle:
            return model.pet.sleeping ? UI.bgNight : UI.bgDay
        case .gallery, .card, .keyboard, .settings:
            return UI.bgDay
        }
    }

    /// View point -> the firmware's 466x466 coordinate space.
    private func toScreenSpace(_ p: CGPoint, in size: CGSize) -> CGPoint {
        let s = min(size.width, size.height) / TP.screen
        guard s > 0 else { return .zero }
        return CGPoint(x: (p.x - (size.width - TP.screen * s) / 2) / s,
                       y: (p.y - (size.height - TP.screen * s) / 2) / s)
    }

    // MARK: - Render

    private func render(_ ctx: GraphicsContext) {
        let pet = model.pet
        let now = model.millis

        if pet.awaitingStarter {
            renderStarterSelect(ctx)
            return
        }

        if screen == .gallery {
            renderGallery(ctx, now: now)
            return
        }
        if screen == .card {
            renderCard(ctx, now: now)
            return
        }
        if screen == .keyboard {
            renderKeyboard(ctx)
            return
        }
        if screen == .game {
            renderGame(ctx, now: now)
            return
        }
        if screen == .sack {
            renderSack(ctx, now: now)
            return
        }
        if screen == .settings {
            renderSettings(ctx)
            return
        }
        if screen == .battle {
            renderBattle(ctx, now: now)
            return
        }

        let hour = SceneRenderer.hour(epoch: pet.lastSeenEpoch)
        let night = SceneRenderer.isNight(hour: hour, sleeping: pet.sleeping)
        let biome = pet.isEgg ? 0 : Int(TPDexBiome(pet.speciesId))
        SceneRenderer.draw(ctx, biome: biome, now: now, night: night, hour: hour)

        let ink = UI.inkColor(night: night)
        let panel = night ? UI.bgNight : UI.bgDay

        if pet.ceremony != TPCeremony.none {
            drawHeader(ctx, name: TPDexName(pet.speciesId),
                       nameColor: TPDexAccent(pet.speciesId),
                       message: pet.ceremonyMessage, ink: ink)
            drawCeremony(ctx, now: now, ink: ink)
            return
        }

        if pet.isEgg {
            drawHeader(ctx, name: pet.headerName, nameColor: ink,
                       message: pet.eggMessage, ink: ink)
            drawEgg(ctx, cracks: pet.eggCracks)
            ctx.fillRect(0, 312, TP.screen, 154, panel)
            // Drawn after the panel: at y=316 the label sits inside the
            // panel's rect (312..466), so painting it first buried it under
            // the fill and a rare/legendary egg never showed its label.
            if let rarity = pet.eggRarityLabel {
                let c: UInt16 = pet.eggRarity == 3 ? UI.barWarn : 0x4C98
                ctx.gfxTextCentered(rarity, 316, 2, c)
            }
            ctx.gfxTextCentered(pet.pokedexLine, 348, 2, ink)
        } else {
            drawHeader(ctx, name: pet.headerName,
                       nameColor: night ? UI.inkNight : TPDexAccent(pet.speciesId),
                       message: pet.statusMessage, ink: ink)
            drawStreakBadge(ctx, ink: ink)
            drawPet(ctx, ink: ink, now: now)
            drawBath(ctx, now: now)
            // Port of drawPetPMD's trailing heart draw, following the creature.
            if pet.showHeart {
                ctx.drawIcon(TPIcon.heart, model.pose.x + 50, TP.petGround - 190, scale: 2)
            }
            drawPoops(ctx, count: Int(pet.poops))
            ctx.fillRect(0, 312, TP.screen, 154, panel)
            drawBars(ctx, ink: ink)
            drawButtons(ctx, ink: ink, sleeping: pet.sleeping)
            drawCelebration(ctx)
            // Exactly upstream's precedence: evolution first, then the neglect
            // ending, then the voluntary farewell — they share screen space.
            if pet.wantsEvolveButton {
                drawEvolveButton(ctx, now: now)
            } else if pet.canRunawayNow {
                drawEndingButton(ctx, now: now, text: pet.runawayButtonText,
                                 fill: rgb565(0x3a, 0x44, 0x5a),
                                 border: rgb565(0x70, 0x80, 0x98),
                                 textColor: rgb565(0xc8, 0xd2, 0xe0),
                                 amplitude: 3, rate: 0.003)
            } else if pet.wantsFarewellButton {
                drawEndingButton(ctx, now: now, text: pet.farewellButtonText,
                                 fill: UI.barWarn, border: UI.ink, textColor: UI.ink,
                                 amplitude: 4, rate: 0.005)
            }
        }

        if pet.sleeping { ctx.gfxText("Zz", 320, 130, 3, UI.inkNight) }
        if now < feedMenuUntil { drawFeedMenu(ctx, ink: ink) }
        if now < confirmUntil { drawReleaseDialog(ctx) }
        if choice != .none { drawChoiceDialog(ctx, choice: choice) }

        // Ported from ShadowEnemyx/TamaPoke ("Expanded") -- see
        // upstream-expanded/README.md.
        if !pet.isEgg, pet.ceremony == TPCeremony.none {
            if TPPet.shared.expeditionHudState != 0 { drawExpeditionHud(ctx) }
            if gameMenuOpen { drawGameMenu(ctx) }
            if TPBattle.shared.wildPromptActive { drawWildPrompt(ctx) }
        }
    }

    private func drawExpeditionHud(_ ctx: GraphicsContext) {
        let pet = model.pet
        let state = pet.expeditionHudState
        let color: UInt16 = state == 2 ? UI.barOK : (state == 3 ? UI.barWarn : 0x4C98)
        let r = TP.expeditionHud
        ctx.fillRoundRect(r.minX, r.minY, r.width, r.height, 8, UI.white)
        ctx.drawRoundRect(r.minX, r.minY, r.width, r.height, 8, color)
        ctx.fillCircle(r.minX + 17, r.minY + 17, 9, color)
        let mark = state == 2 ? "!" : (state == 3 ? "+" : ">")
        ctx.gfxText(mark, r.minX + 14, TP.textTop(centeredOn: r.minY + 17, size: 1), 1, UI.white)
        ctx.gfxText(pet.expeditionHudLabel, r.minX + 31,
                    TP.textTop(centeredOn: r.minY + r.height / 2, size: 1), 1, UI.ink)
    }

    /// Port of `drawGameMenu`: five tiles now, not two -- Memo/Clean/Type are
    /// ported from ShadowEnemyx/TamaPoke ("Expanded") -- see
    /// upstream-expanded/README.md -- alongside the original Ball and this
    /// port's earlier Catch port. Tile 1 (Catch) keeps ink-on-fill text like
    /// upstream's `i == 1` special case; every other tile is bgDay-on-fill.
    private func drawGameMenu(_ ctx: GraphicsContext) {
        let pet = model.pet
        ctx.fillRoundRect(78, 112, 310, 266, 18, UI.white)
        ctx.drawRoundRect(78, 112, 310, 266, 18, UI.ink)
        ctx.gfxTextCentered(pet.playTitleText, 124, 3, UI.ink)

        let tiles = Self.gameMenuTiles
        let labels = [pet.ballRecordLabel, pet.catchRecordLabel, pet.memoRecordLabel,
                      pet.cleanRecordLabel, pet.typeRecordLabel]
        let cols: [UInt16] = [UI.barBad, UI.barWarn, 0x4C98, UI.barOK, 0xF3B7]
        for i in 0..<5 {
            let t = tiles[i]
            ctx.fillRoundRect(t.minX, t.minY, t.width, t.height, 14, cols[i])
            ctx.drawRoundRect(t.minX, t.minY, t.width, t.height, 14, UI.ink)
            ctx.gfxTextCentered2(labels[i], t.minX, t.width, TP.textTop(centeredOn: t.midY, size: 2), 2,
                                 i == 1 ? UI.ink : UI.bgDay)
        }
    }

    private func drawWildPrompt(_ ctx: GraphicsContext) {
        let b = TPBattle.shared
        ctx.fillRoundRect(82, 156, 302, 178, 18, UI.white)
        ctx.drawRoundRect(82, 156, 302, 178, 18, UI.ink)
        ctx.gfxTextCentered(b.wildQuestionText, 176, 3, UI.ink)
        ctx.gfxTextCentered(b.wildPromptLine, 206, 2, UI.ink)

        ctx.fillRoundRect(93, 226, 280, 44, 12, UI.barBad)
        ctx.fillRoundRect(93, 278, 280, 44, 12, UI.track)
        ctx.gfxTextCentered(b.fightText, TP.textTop(centeredOn: 226 + 22, size: 2), 2, UI.white)
        ctx.gfxTextCentered(b.laterText, TP.textTop(centeredOn: 278 + 22, size: 2), 2, UI.bgDay)
    }

    private func drawHeader(_ ctx: GraphicsContext, name: String,
                            nameColor: UInt16, message: String, ink: UInt16) {
        ctx.gfxTextCentered(name, 52, 3, nameColor)
        ctx.gfxTextCentered(message, 90, 2, ink)
    }

    /// Draws whichever pose the model settled on this tick, anchored by the
    /// creature's feet on the ground line.
    private func drawPet(_ ctx: GraphicsContext, ink: UInt16, now: UInt64) {
        // Evolving replaces the creature entirely, as upstream's drawPetPMD does
        // before it reaches the pose logic.
        if model.pet.evolvingNow {
            drawEvolveFX(ctx, now: now)
            return
        }
        guard let sprite = model.sprite else {
            drawPetFallback(ctx, ink: ink)
            return
        }
        let pose = model.pose

        guard let a = sprite[pose.act],
              let img = sprite.image(pose.act,
                                     frame: TPSprite.frameIndex(a, elapsedMs: pose.elapsedMs,
                                                                loop: pose.loop))
        else {
            drawPetFallback(ctx, ink: ink)
            return
        }

        let s = sprite.scale(for: a)
        let w = CGFloat(a.w * s), h = CGFloat(a.h * s)
        ctx.draw(Image(decorative: img, scale: 1).interpolation(.none),
                 in: CGRect(x: pose.x - w / 2,
                            y: TP.petGround - CGFloat((a.base > 0 ? a.base : a.h) * s)
                               + pose.yOffset,
                            width: w, height: h))
    }

    /// Shown when the current species has no TPK2 file in the bundle. Reproduces
    /// the firmware's own behaviour with an empty SD card, and is the expected
    /// state for any build that did not have sprites copied in — see README.
    private func drawPetFallback(_ ctx: GraphicsContext, ink: UInt16) {
        ctx.gfxText("?", TP.cx - 18, TP.petCY - 80, 6, ink)
        let lines = TPNoSpritesLines()
        ctx.gfxTextCentered(lines[0], TP.petCY - 4, 2, ink)
        ctx.gfxTextCentered(lines[1], TP.petCY + 20, 2, ink)
    }

    private func drawEgg(_ ctx: GraphicsContext, cracks: UInt8) {
        let rect = CGRect(x: TP.cx - 60, y: TP.petCY - 75, width: 120, height: 150)
        ctx.fill(Path(ellipseIn: rect), with: .color(Color(rgb565(0xf6, 0xf0, 0xdc))))
        ctx.stroke(Path(ellipseIn: rect), with: .color(Color(UI.ink)), lineWidth: 3)
        for spot in [(-22.0, -10.0), (14.0, 8.0), (-6.0, 34.0)] {
            ctx.fillCircle(TP.cx + spot.0, TP.petCY + spot.1, 9, rgb565(0xd8, 0xc9, 0xa4))
        }
        // Crack marks appear at 1 and 2 taps; the third hatches.
        if cracks >= 1 { crack(ctx, from: CGPoint(x: TP.cx + 6, y: TP.petCY - 46), dx: 10) }
        if cracks >= 2 { crack(ctx, from: CGPoint(x: TP.cx - 18, y: TP.petCY + 4), dx: -12) }
    }

    private func crack(_ ctx: GraphicsContext, from: CGPoint, dx: CGFloat) {
        var p = Path()
        p.move(to: from)
        p.addLine(to: CGPoint(x: from.x + dx, y: from.y + 12))
        p.addLine(to: CGPoint(x: from.x, y: from.y + 24))
        p.addLine(to: CGPoint(x: from.x + dx, y: from.y + 36))
        ctx.stroke(p, with: .color(Color(UI.ink)), lineWidth: 3)
    }

    private func drawPoops(_ ctx: GraphicsContext, count: Int) {
        for i in 0..<count {
            ctx.drawIcon(TPIcon.poop, 36 + CGFloat(i) * 46, 244, scale: 2)
        }
    }

    private func drawBars(_ ctx: GraphicsContext, ink: UInt16) {
        let pet = model.pet
        let rows: [(CGFloat, CGFloat, Int, UInt8)] = [
            (78, 318, 0, pet.fullness), (244, 318, 1, pet.joy),
            (78, 346, 2, pet.energy),   (244, 346, 3, pet.hygiene),
        ]
        for (x, y, label, value) in rows {
            let bx = x + 48, bw: CGFloat = 100, bh: CGFloat = 15
            // Same sag as the stat card's rows (see drawCardStat): the label
            // shares the bar's top y upstream, which only looks centred with
            // its shorter bitmap glyphs.
            ctx.gfxText(TPBarLabel(label), x, TP.textTop(centeredOn: y + bh / 2, size: 2), 2, ink)
            let fill: UInt16 = value >= 50 ? UI.barOK : (value >= 25 ? UI.barWarn : UI.barBad)
            ctx.fillRoundRect(bx, y, bw, bh, 4, UI.track)
            let fw = (bw - 4) * CGFloat(value) / 100
            if fw > 0 { ctx.fillRoundRect(bx + 2, y + 2, fw, bh - 4, 3, fill) }
        }
    }

    private func drawButtons(_ ctx: GraphicsContext, ink: UInt16, sleeping: Bool) {
        for (i, b) in Self.buttons.enumerated() {
            let off = sleeping && i != 2   // asleep, only the light button works
            if !sleeping {
                ctx.fillRoundRect(b.x - TP.btnHalf, b.y - TP.btnHalf,
                                  TP.btnHalf * 2, TP.btnHalf * 2, 14, UI.white)
            }
            ctx.drawRoundRect(b.x - TP.btnHalf, b.y - TP.btnHalf,
                              TP.btnHalf * 2, TP.btnHalf * 2, 14, ink)
            // 16x16 at scale 2, drawn from its top-left corner: the firmware's
            // `cx - 16, cy - 16` centres a 32px icon on the button.
            if !off { ctx.drawIcon(b.icon, b.x - 16, b.y - 16, scale: 2) }
        }
    }

    private func drawFeedMenu(_ ctx: GraphicsContext, ink: UInt16) {
        ctx.fillRoundRect(101, 288, 264, 64, 14, UI.white)
        ctx.drawRoundRect(101, 288, 264, 64, 14, ink)
        ctx.drawIcon(TPIcon.food, 110, 296, scale: 3)
        ctx.drawIcon(TPIcon.berryBlue, 176, 296, scale: 3)
        ctx.drawIcon(TPIcon.berryGreen, 242, 296, scale: 3)
        ctx.drawIcon(TPIcon.candy, 308, 296, scale: 3)
    }

    // MARK: - Decisions

    /// The red "EVOLVE!" call to action. Upstream pulses the rectangle itself by
    /// ±5px off a sine of millis, so the button breathes rather than blinking.
    private func drawEvolveButton(_ ctx: GraphicsContext, now: UInt64) {
        let p = CGFloat(Int(5 * sin(Double(now) * 0.006)))
        let r = TP.evoBtn.insetBy(dx: -p, dy: -p)
        ctx.fillRoundRect(r.minX, r.minY, r.width, r.height, 18, UI.barBad)
        ctx.drawRoundRect(r.minX, r.minY, r.width, r.height, 18, UI.white)
        ctx.drawRoundRect(r.minX + 2, r.minY + 2, r.width - 4, r.height - 4, 16, UI.white)
        let t = model.pet.evolveButtonText
        ctx.gfxText(t, TP.cx - ctx.gfxTextWidth(t, 3) / 2,
                    TP.textTop(centeredOn: r.midY, size: 3), 3, UI.white)
    }

    /// The farewell and runaway calls to action share a rectangle and differ only
    /// in palette and pulse, so they share a draw.
    private func drawEndingButton(_ ctx: GraphicsContext, now: UInt64, text: String,
                                  fill: UInt16, border: UInt16, textColor: UInt16,
                                  amplitude: Double, rate: Double) {
        let p = CGFloat(Int(amplitude * sin(Double(now) * rate)))
        let r = TP.farBtn.insetBy(dx: -p, dy: -p)
        ctx.fillRoundRect(r.minX, r.minY, r.width, r.height, 16, fill)
        ctx.drawRoundRect(r.minX, r.minY, r.width, r.height, 16, border)
        ctx.gfxText(text, TP.cx - ctx.gfxTextWidth(text, 2) / 2,
                    TP.textTop(centeredOn: r.midY, size: 2), 2, textColor)
    }

    /// Two stacked options over a white card: act, or keep things as they are.
    private func drawChoiceDialog(_ ctx: GraphicsContext, choice: Choice) {
        let pet = model.pet
        let question: String, act: String, keep: String
        let actFill: UInt16, actInk: UInt16, keepFill: UInt16, keepInk: UInt16
        if choice == .evolve {
            question = pet.evolveQuestion; act = pet.evolveButtonText; keep = pet.evolveKeepText
            actFill = UI.barBad; actInk = UI.white; keepFill = UI.track; keepInk = UI.ink
        } else {
            question = pet.farewellQuestion; act = pet.farewellGoText; keep = pet.farewellStayText
            actFill = UI.barWarn; actInk = UI.ink; keepFill = UI.barOK; keepInk = UI.white
        }

        ctx.fillRoundRect(73, 156, 320, 188, 16, UI.white)
        ctx.drawRoundRect(73, 156, 320, 188, 16, UI.ink)
        ctx.gfxTextCentered(question, 176, 2, UI.ink)

        let a = TP.choiceAction, k = TP.choiceKeep
        ctx.fillRoundRect(a.minX, a.minY, a.width, a.height, 12, actFill)
        ctx.gfxTextCentered(act, TP.textTop(centeredOn: a.midY, size: 2), 2, actInk)
        ctx.fillRoundRect(k.minX, k.minY, k.width, k.height, 12, keepFill)
        ctx.gfxTextCentered(keep, TP.textTop(centeredOn: k.midY, size: 2), 2, keepInk)

        // The evolve CTA can appear as soon as the level requirement is met
        // (see wantsEvolveButton), before all 4 care stats are actually at
        // 40+ -- tapping "Evolve" here while that's still true used to just
        // silently do nothing and close the dialog, with no indication why.
        // Surface the same ready/blocked line the Progress card shows, so a
        // blocked attempt is explained instead of silently swallowed. Drawn
        // in the gap between the Keep button (ends y 320) and the dialog's
        // own bottom edge (y 344), not above the buttons -- that spot
        // overlapped the action button's own top edge.
        if choice == .evolve, pet.evolutionStatusKind == 2 {
            ctx.gfxTextCentered(pet.evolutionStatus, 326, 1, UI.barWarn)
        }
    }

    // MARK: - Evolution and ceremony animations

    /// Draws one sprite's idle frame standing on `groundY`, optionally as a flat
    /// silhouette. Shared by the evolution flash and the ceremony walk-off.
    private func drawSpriteIdle(_ ctx: GraphicsContext, _ sprite: TPSprite,
                                x: CGFloat, groundY: CGFloat, elapsedMs: UInt64,
                                act: TPAct = .idle, maxScale: Int = 5,
                                silhouette: Bool = false) {
        let use = sprite.has(act) ? act : .idle
        guard let a = sprite[use],
              let img = sprite.image(use, frame: TPSprite.frameIndex(a, elapsedMs: elapsedMs,
                                                                    loop: true))
        else { return }
        let s = sprite.scale(for: a, max: maxScale)
        let w = CGFloat(a.w * s), h = CGFloat(a.h * s)
        let rect = CGRect(x: x - w / 2,
                          y: groundY - CGFloat((a.base > 0 ? a.base : a.h) * s),
                          width: w, height: h)
        if silhouette {
            ctx.drawSilhouette(img, in: rect, UI.ink)
        } else {
            ctx.draw(Image(decorative: img, scale: 1).interpolation(.none), in: rect)
        }
    }

    /// Port of `drawEvolveFX`: a pulsing halo, turning rays, the old and new
    /// forms flickering against each other, sparks, and a white-out reveal.
    private func drawEvolveFX(_ ctx: GraphicsContext, now: UInt64) {
        let t = CGFloat(model.pet.evolveProgress)      // 0..1
        let cx = TP.cx, cy = TP.petGround - 96
        let n = Double(now)

        let halo = 36 + t * 150 + CGFloat(8 * sin(n * 0.02))
        for k in 0..<4 {
            let r = halo - CGFloat(k) * 7
            if r > 0 { ctx.strokeCircle(cx, cy, r, UI.white) }
        }

        let base = n * 0.004
        for i in 0..<12 {
            let a = base + Double(i) * (.pi / 6)
            let len = 90 + 70 * (0.5 + 0.5 * sin(n * 0.012 + Double(i)))
            ctx.drawLine(cx, cy, cx + CGFloat(cos(a) * len), cy + CGFloat(sin(a) * len), UI.white)
        }

        // Flicker between the two forms, quickening as it goes, then settle on
        // the new one for the flash.
        let period = UInt64(60 + 220 * (1 - t))
        let showOld = t < 0.9 && model.evoSprite != nil && (now / max(period, 1)) % 2 == 0
        if showOld, let old = model.evoSprite {
            drawSpriteIdle(ctx, old, x: cx, groundY: TP.petGround, elapsedMs: 0, silhouette: true)
        } else if let new = model.sprite {
            drawSpriteIdle(ctx, new, x: cx, groundY: TP.petGround, elapsedMs: 0, silhouette: true)
        }

        for i in 0..<10 {
            let a = Double(i) * (.pi / 5) + Double(t) * 4.0
            let d = CGFloat((now / 14 + UInt64(i) * 33) % 200)
            let sx = cx + CGFloat(cos(a)) * d, sy = cy + CGFloat(sin(a)) * d
            ctx.fillRect(sx - 2, sy - 2, 5, 5,
                         i & 1 == 1 ? rgb565(0xff, 0xe0, 0x70) : UI.white)
        }

        if t > 0.9 { ctx.fillCircle(cx, cy, 300 * (t - 0.9) / 0.1, UI.white) }
    }

    /// Port of `drawCeremony`: the two endings. A farewell gets a golden halo,
    /// rising hearts and a bow before it walks off right; a runaway gets rain,
    /// a flinch and a fading walk off left.
    private func drawCeremony(_ ctx: GraphicsContext, now: UInt64, ink: UInt16) {
        let pet = model.pet
        let t = CGFloat(pet.ceremonyProgress)          // 0..1 over ten seconds
        let panic = pet.ceremony == .runaway
        let n = Double(now)
        var x = TP.cx
        var act = TPAct.idle
        var fade = false

        if panic {
            for i in 0..<46 {
                let rx = CGFloat((UInt64(i) * 47 + now / 3) % 466)
                let ry = CGFloat((UInt64(i) * 91 + now / 2) % 470)
                ctx.drawLine(rx, ry, rx - 3, ry + 12, rgb565(0x6a, 0x84, 0xb0))
            }
            if t < 0.30 {
                act = .hurt
                x = TP.cx + CGFloat(4 * sin(n * 0.04))
            } else {
                act = .walkL
                x = TP.cx - ((t - 0.30) / 0.70) * (TP.cx + 120)
                fade = t > 0.6 && (now / 160) % 2 == 0
            }
        } else {
            // Pulsing golden halo.
            let gcy = TP.petGround - 96
            for k in 0..<4 {
                let r = 60 + CGFloat(k) * 34 + CGFloat(10 * sin(n * 0.02))
                ctx.strokeCircle(TP.cx, gcy, r, rgb565(0xff, 0xdf, 0x8a))
            }
            for i in 0..<16 {
                let px = CGFloat((i * 71 + 28) % 466)
                let py = 410 - CGFloat((now / 8 + UInt64(i) * 70) % 360)
                if py < 30 { continue }
                if i % 4 == 0 {
                    ctx.drawIcon(TPIcon.heart, px - 8, py - 8, scale: 1)
                } else {
                    ctx.fillRect(px, py, 4, 4,
                                 i % 2 == 1 ? rgb565(0xff, 0xe7, 0x9f) : rgb565(0xff, 0x9a, 0xc0))
                }
            }
            if t < 0.45 {
                act = .pose
            } else {
                act = .walkR
                x = TP.cx + ((t - 0.45) / 0.55) * (TP.cx + 140)
            }
        }

        if let sprite = model.sprite {
            drawSpriteIdle(ctx, sprite, x: x, groundY: TP.petGround, elapsedMs: now,
                           act: act, silhouette: panic ? fade : false)
            if !panic, pet.showHeart {
                ctx.drawIcon(TPIcon.heart, x + 50, TP.petGround - 190, scale: 2)
            }
        }

        // A tear, while it is still standing there.
        if panic, t < 0.55 {
            let ty = TP.petGround - 150 + CGFloat((now / 6) % 40)
            ctx.fillRect(x + 6, ty, 3, 6, rgb565(0x9a, 0xc4, 0xe8))
        }
    }

    /// Flame and streak count, top-left of the idle screen.
    private func drawStreakBadge(_ ctx: GraphicsContext, ink: UInt16) {
        guard model.pet.streak >= 1 else { return }
        drawFlame(ctx, x: 26, y: 16, height: 17)
        ctx.gfxText("\(model.pet.streak)", 48, TP.textTop(centeredOn: 16 + 17.0 / 2, size: 2), 2, ink)
    }

    /// Temporary banner for a new medal or a streak milestone.
    private func drawCelebration(_ ctx: GraphicsContext) {
        let pet = model.pet
        let title: String, detail: String
        if pet.showMedal, let name = pet.newMedalName {
            title = pet.medalBannerTitle
            detail = name
        } else if pet.showMilestone {
            title = pet.milestoneTitle
            detail = pet.milestoneLine
        } else {
            return
        }
        ctx.fillRoundRect(73, 150, 320, 96, 16, UI.barWarn)
        ctx.drawRoundRect(73, 150, 320, 96, 16, UI.ink)
        ctx.gfxTextCentered(title, 176, 3, UI.ink)
        ctx.gfxTextCentered(detail, 212, 2, UI.ink)
    }

    /// Port of upstream's `drawBath`: soap suds over the creature — no tub.
    ///
    /// The bubbles sway on a sine, drift upward as the three seconds run down,
    /// and in the last 800ms pop into little sparkle crosses.
    private func drawBath(_ ctx: GraphicsContext, now: UInt64) {
        let until = model.bathUntil
        guard until > now else { return }
        let left = until - now

        // Saturating, not `bathDuration - left`: upstream does this in wrapping
        // uint32_t arithmetic, and the same expression traps in Swift the moment
        // `left` exceeds the duration.
        let elapsed = GameModel.bathDuration > left ? GameModel.bathDuration - left : 0

        if left > 800 {
            let t = Double(now) / 220.0
            for b in model.bubbles {
                let bx = b.x + CGFloat(sin(t + Double(b.phase)) * 6)
                let by = b.y - CGFloat(elapsed / 90)
                ctx.fillCircle(bx, by, b.r, UI.white)
                ctx.strokeCircle(bx, by, b.r, 0x7E3D)
                // The little highlight that reads as a soap bubble.
                ctx.fillCircle(bx - b.r / 3, by - b.r / 3, b.r / 4, UI.bgDay)
            }
        } else {
            for i in 0..<8 {
                let b = model.bubbles[i]
                let sx = b.x + CGFloat(i % 3) * 6 - 6
                let sy = b.y - 18
                let col: UInt16 = i % 2 == 1 ? UI.barWarn : UI.white
                ctx.fillRect(sx - 6, sy - 1, 13, 3, col)
                ctx.fillRect(sx - 1, sy - 6, 3, 13, col)
            }
        }
    }

    /// "Let it go?" — upstream's long-press confirmation, two buttons.
    private func drawReleaseDialog(_ ctx: GraphicsContext) {
        let pet = model.pet
        ctx.fillRoundRect(94, 168, 278, 152, 16, UI.white)
        ctx.drawRoundRect(94, 168, 278, 152, 16, UI.ink)
        ctx.gfxTextCentered(pet.releaseQuestion, 196, 2, UI.ink)
        let yes = TP.releaseYes, no = TP.releaseNo
        ctx.fillRoundRect(yes.minX, yes.minY, yes.width, yes.height, 12, UI.barOK)
        ctx.gfxText(pet.yesText, yes.midX - ctx.gfxTextWidth(pet.yesText, 2) / 2,
                    TP.textTop(centeredOn: yes.midY, size: 2), 2, UI.white)
        ctx.fillRoundRect(no.minX, no.minY, no.width, no.height, 12, UI.barBad)
        ctx.gfxText(pet.noText, no.midX - ctx.gfxTextWidth(pet.noText, 2) / 2,
                    TP.textTop(centeredOn: no.midY, size: 2), 2, UI.white)
    }

    // MARK: - Settings

    /// Upstream's clock screen, minus the clock.
    ///
    /// Its hour/minute dial exists because the ESP32 has no idea what time it is
    /// and the sky depends on it. iOS already knows, and pointing the game at a
    /// hand-set time instead of the system clock is precisely the bug that made
    /// the sky run nine hours early. What remains is the rest of that screen:
    /// the language picker and the sound toggle, which are real settings.
    // "KR" rather than the ISO 639-1 code "KO" -- matches how the other six
    // codes here are already country/keyboard-style abbreviations, not
    // language-code-standard ones (there is no "FR"/"DE" vs "France"/German"
    // distinction to make, but "KR" is the more immediately recognizable
    // 2-letter label for Korean to a Korean-reading user).
    //
    // "kr" (lowercase, 8th slot) is a second, partial Korean mode: only
    // species names and the dex screen's own chrome switch to Korean (see
    // isDexKorean below); every other string stays in English. TPLanguage/
    // TPSetLanguage map this 8-value index to (gLang, gDexNamesKorean) --
    // see TPPet.mm.
    private static let langCodes = ["ES", "EN", "FR", "DE", "IT", "PT", "KR", "kr"]

    /// True for both Korean UI modes ("KR" full, "kr" partial) -- gates the
    /// dex screen's own labels (which are tied to showing Korean species
    /// names, not to the rest of the UI's language). Dex *entry* text
    /// wrapping is intentionally not gated by this: that text comes from an
    /// unlocalized external file (see TPDexEntryText), so only full "KR"
    /// mode assumes it might actually be Korean.
    private static func isDexKorean(_ idx: Int) -> Bool {
        let code = langCodes[idx]
        return code == "KR" || code == "kr"
    }
    private static let langPill = CGRect(x: 336, y: 296, width: 96, height: 30)
    private static let sndPill = CGRect(x: 34, y: 296, width: 96, height: 30)

    private func renderSettings(_ ctx: GraphicsContext) {
        ctx.fillRect(0, 0, TP.screen, TP.screen, UI.bgDay)
        ctx.fillCircle(TP.cx, TP.cy, 231, UI.bgDay)
        ctx.gfxTextCentered(model.pet.settingsTitle, 44, 3, UI.ink)

        // Local time, shown rather than set: it comes from the device.
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        let clock = f.string(from: Date())
        ctx.gfxText(clock, TP.cx - 105, 120, 7, UI.ink)
        ctx.gfxTextCentered(TimeZone.current.identifier, 210, 2, UI.track)

        // Three levels (SILENT/VIBRATE/FULL). Each gets its own pill fill --
        // VIBRATE used to share SILENT's plain-white fill and differ only in
        // its label text, which read as "nothing happened" when cycling off
        // FULL, since the eye catches the fill colour before the text.
        let s = Self.sndPill
        let sndFill: UInt16
        let sndTextColor: UInt16
        switch model.soundMode {
        case .full:    sndFill = UI.barOK;   sndTextColor = UI.bgDay
        case .vibrate: sndFill = UI.barWarn; sndTextColor = UI.bgDay
        case .silent:  sndFill = UI.white;   sndTextColor = UI.ink
        }
        ctx.fillRoundRect(s.minX, s.minY, s.width, s.height, 8, sndFill)
        ctx.drawRoundRect(s.minX, s.minY, s.width, s.height, 8, UI.ink)
        let sl = model.pet.soundModeLabel(model.soundMode.rawValue)
        ctx.gfxText(sl, s.minX + (s.width - ctx.gfxTextWidth(sl, 2)) / 2,
                    TP.textTop(centeredOn: s.midY, size: 2), 2, sndTextColor)

        let l = Self.langPill
        ctx.fillRoundRect(l.minX, l.minY, l.width, l.height, 8, UI.white)
        ctx.drawRoundRect(l.minX, l.minY, l.width, l.height, 8, UI.ink)
        let lp = "\(Self.langCodes[Int(TPLanguage())]) >"
        ctx.gfxText(lp, l.minX + (l.width - ctx.gfxTextWidth(lp, 2)) / 2,
                    TP.textTop(centeredOn: l.midY, size: 2), 2, UI.ink)

        ctx.gfxTextCentered(model.pet.backHint, 410, 2, UI.track)
    }

    private func settingsTap(_ p: CGPoint) {
        if Self.sndPill.contains(p) {
            model.cycleSound()
            return
        }
        if Self.langPill.contains(p) {
            TPSetLanguage((TPLanguage() + 1) % UInt8(Self.langCodes.count))
            model.playSfx(.tap)
            return
        }
        if p.y > 380 { screen = .idle }
    }

    // MARK: - Rename keyboard

    /// 26 letters plus "." and "-", then backspace and OK.
    private static let kbKeys = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ.-")
    /// Every jamo as its own key, composed into syllables by
    /// `Sources/Core/hangul.cpp` — the same automaton the browser keyboard
    /// calls, so the two behave identically. Ids are hangul.h's enum:
    /// ㄱㄴㄷㄹㅁㅂ / ㅅㅇㅈㅊㅋㅌ / ㅍㅎㄲㄸㅃㅆ / ㅉㅏㅐㅑㅓㅔ / ㅕㅗㅛㅜㅠㅡ / ㅣ
    private static let kbJamo: [Int32] = [
        0, 2, 3, 5, 6, 7,
        9, 11, 12, 14, 15, 16,
        17, 18, 1, 4, 8, 10,
        13, 19, 20, 21, 23, 24,
        25, 27, 31, 32, 36, 37,
        39,
    ]
    private static let kbCols = 6
    private static let kbX: CGFloat = 40
    private static let kbY: CGFloat = 150
    private static let kbW: CGFloat = 64
    private static let kbH: CGFloat = 52
    private static let kbHangulH: CGFloat = 42
    private static let kbLangPill = CGRect(x: 300, y: 84, width: 82, height: 40)

    private var kbRowCount: Int { kbKorean ? 7 : 5 }
    private var kbSlotCount: Int { kbKorean ? 41 : 30 }   // keys + backspace + OK
    private var kbKeyCount: Int { kbKorean ? Self.kbJamo.count : Self.kbKeys.count }
    private var kbKeyH: CGFloat { kbKorean ? Self.kbHangulH : Self.kbH }

    private func renderKeyboard(_ ctx: GraphicsContext) {
        ctx.fillRect(0, 0, TP.screen, TP.screen, UI.bgDay)
        ctx.fillCircle(TP.cx, TP.cy, 231, UI.bgDay)
        ctx.gfxTextCentered(model.pet.nameLabel, 56, 2, UI.ink)

        ctx.fillRoundRect(83, 84, 208, 40, 8, UI.white)
        ctx.drawRoundRect(83, 84, 208, 40, 8, UI.ink)
        ctx.gfxText(nameDraft.isEmpty ? "_" : nameDraft, 95, 94, 3, UI.ink)

        // 한/영 toggle, in the same spot the starter picker puts its language pill.
        let lp = Self.kbLangPill
        ctx.fillRoundRect(lp.minX, lp.minY, lp.width, lp.height, 8,
                          kbKorean ? UI.ink : UI.white)
        ctx.drawRoundRect(lp.minX, lp.minY, lp.width, lp.height, 8, UI.ink)
        let lpText = kbKorean ? "한" : "ABC"
        ctx.gfxText(lpText, lp.midX - ctx.gfxTextWidth(lpText, 2) / 2,
                    TP.textTop(centeredOn: lp.midY, size: 2), 2,
                    kbKorean ? UI.bgDay : UI.ink)

        let slots = kbSlotCount, keys = kbKeyCount, kh = kbKeyH
        for i in 0..<slots {
            if i >= keys && i < slots - 2 { continue }   // gap before <- / OK
            let x = Self.kbX + CGFloat(i % Self.kbCols) * Self.kbW
            let y = Self.kbY + CGFloat(i / Self.kbCols) * kh
            let special = i >= slots - 2
            ctx.fillRoundRect(x, y, Self.kbW - 6, kh - 6, 6,
                              special ? UI.barWarn : UI.white)
            ctx.drawRoundRect(x, y, Self.kbW - 6, kh - 6, 6, UI.ink)
            let keyTextY = TP.textTop(centeredOn: y + (kh - 6) / 2, size: 2)
            let label: String
            if special {
                label = i == slots - 2 ? "<-" : "OK"
            } else if kbKorean {
                label = String(cString: tph_jamo_utf8(Self.kbJamo[i]))
            } else {
                label = String(Self.kbKeys[i])
            }
            ctx.gfxText(label, x + Self.kbW / 2 - 3 - ctx.gfxTextWidth(label, 2) / 2,
                        keyTextY, 2, UI.ink)
        }
    }

    /// The draft lives in the C++ automaton rather than in this view, so a
    /// half-typed syllable survives a redraw and backspace can walk back
    /// one jamo at a time.
    private func kbSync() { nameDraft = String(cString: tph_text()) }

    private func keyboardTap(_ p: CGPoint) {
        if Self.kbLangPill.contains(p) {
            kbKorean.toggle()
            tph_set(nameDraft)          // stop composing across the switch
            model.playSfx(.tap)
            return
        }
        let kh = kbKeyH
        let col = Int((p.x - Self.kbX) / Self.kbW)
        let row = Int((p.y - Self.kbY) / kh)
        guard col >= 0, col < Self.kbCols, row >= 0, row < kbRowCount else { return }
        let i = row * Self.kbCols + col
        let slots = kbSlotCount
        guard i < slots else { return }

        if i == slots - 2 {
            tph_backspace()
            kbSync()
        } else if i == slots - 1 {
            model.pet.renamePet(nameDraft)
            screen = .card
        } else if i < kbKeyCount {
            // Stop one character short of Pet::nick's capacity, so nothing
            // the keyboard shows is silently truncated by rename().
            let cap = Int(model.pet.nickCapacity)
            if kbKorean {
                guard Int(tph_byte_len()) + 3 <= cap else { model.playSfx(.deny); return }
                tph_press_jamo(Self.kbJamo[i])
            } else {
                guard Int(tph_byte_len()) + 1 <= cap, Int(tph_char_len()) < 11 else {
                    model.playSfx(.deny); return
                }
                tph_press_ascii(CChar(Self.kbKeys[i].asciiValue ?? 63))
            }
            kbSync()
        }
    }

    // MARK: - Minigames

    /// Shared backdrop for both minigames: the creature's own habitat, so they
    /// do not look like a different app. Upstream's `drawGameScene`.
    private func drawGameScene(_ ctx: GraphicsContext, now: UInt64) -> UInt16 {
        let pet = model.pet
        let hour = SceneRenderer.hour(epoch: pet.lastSeenEpoch)
        let night = SceneRenderer.isNight(hour: hour, sleeping: false)
        let biome = pet.isEgg ? 0 : Int(TPDexBiome(pet.speciesId))
        SceneRenderer.draw(ctx, biome: biome, now: now, night: night, hour: hour)
        return UI.inkColor(night: night)
    }

    private func renderGame(_ ctx: GraphicsContext, now: UInt64) {
        switch gameMode {
        case 1: renderCatchGame(ctx, now: now); return
        case 2: renderMemoGame(ctx, now: now); return
        case 3: renderCleanGame(ctx, now: now); return
        case 4: renderTypeGame(ctx, now: now); return
        default: break
        }
        renderBallGame(ctx, now: now)
    }

    private func renderBallGame(_ ctx: GraphicsContext, now: UInt64) {
        let pet = model.pet
        let ink = drawGameScene(ctx, now: now)
        let g = model.ball

        if g.overUntil != 0 {
            let score = pet.scoreLine(g.score)
            ctx.gfxText(score, TP.cx - ctx.gfxTextWidth(score, 4) / 2, 160, 4, ink)
            if g.newHigh, g.score > 0 {
                ctx.gfxTextCentered(pet.newRecordText, 214, 2, UI.barWarn)
            } else {
                ctx.gfxTextCentered(pet.recordLine(pet.gameHigh), 214, 2, ink)
            }
            ctx.gfxTextCentered(pet.playResultMessage(g.score), 250, 2, ink)
            return
        }

        let s = "\(g.score)"
        ctx.gfxText(s, TP.cx - ctx.gfxTextWidth(s, 4) / 2, 30, 4, ink)
        ctx.gfxTextCentered(pet.shortRecordLine(pet.gameHigh), 76, 2, ink)
        for i in 0..<3 {
            let cx = 180 + CGFloat(i) * 28
            if i < 3 - g.misses { ctx.fillCircle(cx, 104, 6, UI.barBad) }
            else { ctx.strokeCircle(cx, 104, 6, UI.track) }
        }

        // The creature chases the ball along the ground.
        if let sprite = model.sprite {
            var act = TPAct.idle
            if g.ballX > g.petX + 4 { act = .walkR }
            else if g.ballX < g.petX - 4 { act = .walkL }
            if !sprite.has(act) { act = .idle }
            if let a = sprite[act],
               let img = sprite.image(act, frame: TPSprite.frameIndex(a, elapsedMs: now, loop: true)) {
                let sc = sprite.scale(for: a, max: 3)
                let w = CGFloat(a.w * sc), h = CGFloat(a.h * sc)
                ctx.draw(Image(decorative: img, scale: 1).interpolation(.none),
                         in: CGRect(x: g.petX - w / 2,
                                    y: 394 - CGFloat((a.base > 0 ? a.base : a.h) * sc),
                                    width: w, height: h))
            }
        }

        // Expanding impact ring, upstream's soft hit feedback.
        let since = now &- g.hitAt
        if g.hitAt != 0, since < 260 {
            let rad = 22 + CGFloat(since) / 6
            ctx.strokeCircle(g.hitX, g.hitY, rad, rgb565(0xff, 0xe7, 0x9f))
            ctx.strokeCircle(g.hitX, g.hitY, rad - 2, rgb565(0xff, 0xd9, 0x8a))
        }

        ctx.drawIcon(TPIcon.play, g.ballX - 24, g.ballY - 24, scale: 3)
    }

    /// Ported from ShadowEnemyx/TamaPoke ("TamaPoke — Expanded"), a separate
    /// community fork -- not from the upstream/ submodule. See
    /// upstream-expanded/README.md. Mirrors renderCatchGame in that fork's
    /// TamaPoke.ino.
    private func renderCatchGame(_ ctx: GraphicsContext, now: UInt64) {
        let pet = model.pet
        let ink = drawGameScene(ctx, now: now)
        let g = model.catchGame

        if g.overUntil != 0 {
            let score = pet.scoreLine(g.score)
            ctx.gfxText(score, TP.cx - ctx.gfxTextWidth(score, 4) / 2, 160, 4, ink)
            if g.newHigh, g.score > 0 {
                ctx.gfxTextCentered(pet.newRecordText, 214, 2, UI.barWarn)
            } else {
                ctx.gfxTextCentered(pet.recordLine(pet.catchHigh), 214, 2, ink)
            }
            ctx.gfxTextCentered(pet.playResultMessage(g.score), 250, 2, ink)
            return
        }

        ctx.gfxTextCentered(pet.catchTitleText, 32, 3, ink)
        ctx.gfxText(pet.scoreLine(g.score), 50, 78, 2, ink)
        let rec = pet.shortRecordLine(pet.catchHigh)
        ctx.gfxText(rec, 294, 78, 2, ink)
        for i in 0..<3 {
            let cx: CGFloat = 180 + CGFloat(i) * 28
            if i < 3 - g.misses { ctx.fillCircle(cx, 104, 6, UI.barBad) }
            else { ctx.strokeCircle(cx, 104, 6, UI.track) }
        }

        ctx.fillCircle(g.targetX, g.targetY, 34, UI.white)
        ctx.strokeCircle(g.targetX, g.targetY, 36, UI.barWarn)
        let icon = g.icon == 0 ? TPIcon.food : (g.icon == 1 ? TPIcon.berryBlue : TPIcon.berryGreen)
        ctx.drawIcon(icon, g.targetX - 24, g.targetY - 24, scale: 3)

        let bw: CGFloat = 280
        let left = g.targetUntil > now ? g.targetUntil - now : 0
        let fw = bw * CGFloat(min(left, 20000)) / 20000
        ctx.fillRoundRect(TP.cx - bw / 2, 362, bw, 16, 5, UI.track)
        if fw > 2 { ctx.fillRoundRect(TP.cx - bw / 2, 362, fw, 16, 5, UI.barOK) }

        let since = now &- g.hitAt
        if g.hitAt != 0, since < 220 {
            ctx.strokeCircle(g.hitX, g.hitY, 42 + CGFloat(since) / 8, UI.barWarn)
        }
    }

    /// Memo minigame: a Simon-style pad sequence. Ported from
    /// ShadowEnemyx/TamaPoke ("Expanded") -- see upstream-expanded/README.md.
    /// Mirrors renderMemoGame in that fork's TamaPoke.ino.
    private func renderMemoGame(_ ctx: GraphicsContext, now: UInt64) {
        let pet = model.pet
        let ink = drawGameScene(ctx, now: now)
        let g = model.memoGame

        if g.overUntil != 0 {
            let score = pet.scoreLine(g.rounds)
            ctx.gfxText(score, TP.cx - ctx.gfxTextWidth(score, 4) / 2, 148, 4, ink)
            let gain = pet.defGainLine(g.gain)
            ctx.gfxText(gain, TP.cx - ctx.gfxTextWidth(gain, 3) / 2, 204, 3, 0x4C98)
            if g.newHigh, g.rounds > 0 {
                ctx.gfxTextCentered(pet.newRecordText, 256, 2, UI.barWarn)
            } else {
                ctx.gfxTextCentered(pet.recordLine(pet.memoHigh), 256, 2, ink)
            }
            return
        }

        ctx.gfxTextCentered(pet.memoRecordLabel, 34, 3, ink)
        ctx.gfxText(pet.roundLine(Int(g.rounds) + 1), 60, 82, 2, ink)
        ctx.gfxText(pet.shortRecordLine(pet.memoHigh), 310, 82, 2, ink)

        let cols: [UInt16] = [UI.barBad, UI.barWarn, 0x4C98, UI.barOK]
        let active = g.showing ? g.activePad : (g.failUntil != 0 ? g.hintPad : -1)
        for i in 0..<4 {
            let px = TPMemoGame.padX[i], py = TPMemoGame.padY[i]
            let fill = i == active ? lerp565(cols[i], UI.white, 5, 8) : cols[i]
            ctx.fillCircle(px, py, 48, fill)
            ctx.strokeCircle(px, py, 52, ink)
            if i == active {
                let pulse = 56 + CGFloat((now / 70) % 5)
                ctx.strokeCircle(px, py, pulse, cols[i])
            }
            if i == g.flashPad, now < g.flashUntil {
                let ringColor: UInt16 = g.flashGood ? UI.barOK : UI.barBad
                ctx.strokeCircle(px, py, 60, ringColor)
                ctx.strokeCircle(px, py, 64, ringColor)
            }
        }

        // Presses landed, not the press about to be made: upstream shows
        // `input + 1`, which starts at 1 and never reaches the sequence
        // length, so the number gives no confirmation that a press
        // registered. Counting from 0 up to the length does.
        let phase = g.failUntil != 0 ? pet.memoWrongText
                  : g.showing ? pet.memoWatchText
                  : pet.memoTurnLine(g.input, of: g.seq.count)
        ctx.fillRoundRect(78, 230, 310, 24, 7, UI.bgDay)
        ctx.drawRoundRect(78, 230, 310, 24, 7, ink)
        let phaseColor: UInt16 = g.failUntil != 0 ? UI.barBad : (g.showing ? UI.barWarn : UI.barOK)
        ctx.gfxTextCentered(phase, TP.textTop(centeredOn: 230 + 12, size: 2), 2, phaseColor)
    }

    /// Clean minigame: scrub dirt spots before three slip past. Ported from
    /// ShadowEnemyx//TamaPoke ("Expanded") -- see upstream-expanded/README.md.
    /// Mirrors renderCleanGame in that fork's TamaPoke.ino.
    private func renderCleanGame(_ ctx: GraphicsContext, now: UInt64) {
        let pet = model.pet
        let ink = drawGameScene(ctx, now: now)
        let g = model.cleanGame

        if g.overUntil != 0 {
            let score = pet.scoreLine(g.score)
            ctx.gfxText(score, TP.cx - ctx.gfxTextWidth(score, 4) / 2, 148, 4, ink)
            let gain = pet.hygGainLine(g.gain)
            ctx.gfxText(gain, TP.cx - ctx.gfxTextWidth(gain, 3) / 2, 204, 3, UI.barOK)
            if g.newHigh, g.score > 0 {
                ctx.gfxTextCentered(pet.newRecordText, 256, 2, UI.barWarn)
            } else {
                ctx.gfxTextCentered(pet.recordLine(pet.cleanHigh), 256, 2, ink)
            }
            return
        }

        ctx.gfxTextCentered(pet.cleanTitleText, 32, 3, ink)
        ctx.gfxText(pet.scoreLine(g.score), 50, 78, 2, ink)
        ctx.gfxText(pet.shortRecordLine(pet.cleanHigh), 294, 78, 2, ink)
        for i in 0..<3 {
            let cx: CGFloat = 180 + CGFloat(i) * 28
            if i < 3 - g.misses { ctx.fillCircle(cx, 104, 6, UI.barBad) }
            else { ctx.strokeCircle(cx, 104, 6, UI.track) }
        }

        for i in 0..<4 where g.alive[i] {
            ctx.fillCircle(g.x[i], g.y[i], 26, rgb565(0x8a, 0x66, 0x45))
            ctx.strokeCircle(g.x[i], g.y[i], 28, UI.ink)
            ctx.fillCircle(g.x[i] - 8, g.y[i] - 8, 5, rgb565(0x62, 0x45, 0x2e))
            ctx.fillCircle(g.x[i] + 10, g.y[i] + 4, 6, rgb565(0x62, 0x45, 0x2e))
        }

        let bw: CGFloat = 280
        let left = g.until > now ? g.until - now : 0
        let fw = bw * CGFloat(min(left, 18000)) / 18000
        ctx.fillRoundRect(TP.cx - bw / 2, 362, bw, 16, 5, UI.track)
        if fw > 2 { ctx.fillRoundRect(TP.cx - bw / 2, 362, fw, 16, 5, UI.barOK) }

        let since = now &- g.hitAt
        if g.hitAt != 0, since < 220 {
            ctx.strokeCircle(g.hitX, g.hitY, 42 + CGFloat(since) / 8, UI.barOK)
        }
    }

    /// Type minigame: a type-effectiveness quiz. Ported from
    /// ShadowEnemyx/TamaPoke ("Expanded") -- see upstream-expanded/README.md.
    /// Mirrors renderTypeGame in that fork's TamaPoke.ino.
    private func renderTypeGame(_ ctx: GraphicsContext, now: UInt64) {
        let pet = model.pet
        let ink = drawGameScene(ctx, now: now)
        let g = model.typeGame

        if g.overUntil != 0 {
            let score = pet.scoreLine(g.score)
            ctx.gfxText(score, TP.cx - ctx.gfxTextWidth(score, 4) / 2, 148, 4, ink)
            let gain = pet.atkGainLine(g.gain)
            ctx.gfxText(gain, TP.cx - ctx.gfxTextWidth(gain, 3) / 2, 204, 3, UI.barBad)
            if g.newHigh, g.score > 0 {
                ctx.gfxTextCentered(pet.newRecordText, 256, 2, UI.barWarn)
            } else {
                ctx.gfxTextCentered(pet.recordLine(pet.typeHigh), 256, 2, ink)
            }
            return
        }

        ctx.gfxTextCentered(pet.typeTitleText, 32, 3, ink)
        ctx.gfxText(pet.scoreLine(g.score), 50, 78, 2, ink)
        ctx.gfxText(pet.shortRecordLine(pet.typeHigh), 294, 78, 2, ink)
        for i in 0..<3 {
            let cx: CGFloat = 180 + CGFloat(i) * 28
            if i < 3 - g.misses { ctx.fillCircle(cx, 104, 6, UI.barBad) }
            else { ctx.strokeCircle(cx, 104, 6, UI.track) }
        }

        let enemyName = pet.typeName(forType: g.enemy)
        let enemyColor = pet.typeColor(forType: g.enemy)
        ctx.fillRoundRect(118, 126, 230, 54, 14, lerp565(enemyColor, UI.white, 4, 8))
        ctx.drawRoundRect(118, 126, 230, 54, 14, ink)
        ctx.gfxTextCentered(enemyName, TP.textTop(centeredOn: 126 + 27, size: 3), 3, UI.ink)

        for i in 0..<3 {
            let bx: CGFloat = 88
            let by: CGFloat = 210 + CGFloat(i) * 60
            let label = pet.typeName(forType: g.choices[i])
            let col = pet.typeColor(forType: g.choices[i])
            ctx.fillRoundRect(bx, by, 290, 48, 12, lerp565(col, UI.white, 5, 8))
            ctx.drawRoundRect(bx, by, 290, 48, 12, ink)
            ctx.gfxTextCentered2(label, bx, 290, TP.textTop(centeredOn: by + 24, size: 2), 2, UI.ink)
        }

        let bw: CGFloat = 280
        let left = g.until > now ? g.until - now : 0
        let fw = bw * CGFloat(min(left, 4200)) / 4200
        ctx.fillRoundRect(TP.cx - bw / 2, 392, bw, 14, 5, UI.track)
        if fw > 2 { ctx.fillRoundRect(TP.cx - bw / 2, 392, fw, 14, 5, UI.barOK) }
    }

    private func renderSack(_ ctx: GraphicsContext, now: UInt64) {
        let pet = model.pet
        let ink = drawGameScene(ctx, now: now)
        let s = model.sack

        if s.overUntil != 0 {
            let hits = pet.hitsLine(s.hits)
            ctx.gfxText(hits, TP.cx - ctx.gfxTextWidth(hits, 4) / 2, 150, 4, ink)
            let gain = pet.strengthGainLine(s.gain)
            ctx.gfxText(gain, TP.cx - ctx.gfxTextWidth(gain, 3) / 2, 210, 3, UI.barBad)
            if s.newHigh, s.hits > 0 {
                ctx.gfxTextCentered(pet.newRecordText, 256, 2, UI.barWarn)
            } else {
                ctx.gfxTextCentered(pet.recordLine(pet.strengthHigh), 256, 2, ink)
            }
            return
        }

        // The sack swings for a moment after each hit.
        let off = s.shake * CGFloat(sin(Double(now) * 0.05))
        let sx = TP.cx + off, top: CGFloat = 86
        ctx.fillRect(TP.cx - 3, 56, 6, top - 56, ink)          // rope
        ctx.fillRect(sx - 4, top - 30, 8, 34, ink)             // chain
        ctx.fillRoundRect(sx - 42, top, 84, 150, 26, rgb565(0xb5, 0x3a, 0x3a))
        ctx.fillRoundRect(sx - 42, top, 84, 22, 18, rgb565(0x7e, 0x28, 0x28))
        ctx.drawRoundRect(sx - 42, top, 84, 150, 26, ink)
        ctx.fillRect(sx - 42, top + 70, 84, 4, rgb565(0x7e, 0x28, 0x28))

        let count = "\(s.hits)"
        ctx.gfxText(count, TP.cx - ctx.gfxTextWidth(count, 6) / 2, 268, 6, ink)
        ctx.gfxTextCentered(pet.hitFastText, 322, 2, ink)

        let left = s.until > now ? s.until - now : 0
        let bw: CGFloat = 280
        let fw = bw * CGFloat(left) / 10000
        ctx.fillRoundRect(TP.cx - bw / 2, 350, bw, 16, 5, UI.track)
        if fw > 2 { ctx.fillRoundRect(TP.cx - bw / 2, 350, fw, 16, 5, UI.barOK) }
    }

    private func gameTap(_ p: CGPoint) {
        switch gameMode {
        case 1: catchGameTap(p); return
        case 2: memoGameTap(p); return
        case 3: cleanGameTap(p); return
        case 4: typeGameTap(p); return
        default: break
        }
        if model.ball.overUntil != 0 { return }
        if p.y < 72 {                       // header leaves without a reward
            screen = .idle
            model.endGames()
            return
        }
        if model.tapBall(p) { model.playSfx(.play) }
    }

    private func catchGameTap(_ p: CGPoint) {
        if model.catchGame.overUntil != 0 { return }
        if p.y < 72 {
            screen = .idle
            model.endGames()
            return
        }
        switch model.tapCatch(p) {
        case .hit:  model.playSfx(.play)
        case .miss: model.playSfx(.deny)
        case .ignored: break
        }
    }

    private func memoGameTap(_ p: CGPoint) {
        if model.memoGame.overUntil != 0 { return }
        if p.y < 72 {
            screen = .idle
            model.endGames()
            model.playSfx(.tap)
            return
        }
        switch model.tapMemo(p) {
        case .pad(let pad), .roundUp(let pad), .finished(let pad):
            model.playSfx(TPSfx(rawValue: TPSfx.memoPad0.rawValue + UInt8(pad)) ?? .memoPad0)
        case .wrong: model.playSfx(.minigameBad)
        case .ignored: break
        }
    }

    private func cleanGameTap(_ p: CGPoint) {
        if model.cleanGame.overUntil != 0 { return }
        if p.y < 72 {
            screen = .idle
            model.endGames()
            model.playSfx(.tap)
            return
        }
        switch model.tapClean(p) {
        case .hit:  model.playSfx(.minigameOK)
        case .miss: model.playSfx(.minigameBad)
        case .ignored: break
        }
    }

    private func typeGameTap(_ p: CGPoint) {
        if model.typeGame.overUntil != 0 { return }
        if p.y < 72 {
            screen = .idle
            model.endGames()
            model.playSfx(.tap)
            return
        }
        switch model.tapType(p) {
        case .hit:  model.playSfx(.minigameOK)
        case .miss: model.playSfx(.minigameBad)
        case .ignored: break
        }
    }

    private func sackTap(_ p: CGPoint) {
        if model.sack.overUntil != 0 { return }
        if p.y < 72 {
            screen = .card
            model.endGames()
            return
        }
        model.tapSack()
    }

    // MARK: - Stat card

    /// Port of `renderCard`: eight pages over the round panel, swiped between.
    private func renderCard(_ ctx: GraphicsContext, now: UInt64) {
        ctx.fillRect(0, 0, TP.screen, TP.screen, UI.bgDay)
        ctx.fillCircle(TP.cx, TP.cy, 231, UI.bgDay)

        switch cardPage {
        case 0:  renderCardProfile(ctx, now: now)
        case 1:  renderCardPersonality(ctx)
        case 2:  renderCardDaily(ctx)
        case 3:  renderCardBox(ctx)
        case 4:  renderCardStats(ctx)
        case 5:  renderCardMedals(ctx)
        case 6:  renderCardProgress(ctx)
        default: renderCardExpedition(ctx)
        }

        // The dot row sits at 382, not upstream's 374: with eight pages the
        // bottom-most box on several pages (Personality's record boxes, the
        // battle page's train button) ends at 368, and the system font's
        // taller boxes already pushed those as low as they can go.
        let dotsX = TP.cx - CGFloat(cardPageCount - 1) * 13
        for i in 0..<cardPageCount {
            let cx = dotsX + CGFloat(i) * 26
            if i == cardPage { ctx.fillCircle(cx, 382, 5, UI.ink) }
            else { ctx.strokeCircle(cx, 382, 4, UI.ink) }
        }
        ctx.gfxTextCentered(model.pet.backHint, 400, 2, UI.track)
    }

    private func renderCardProfile(_ ctx: GraphicsContext, now: UInt64) {
        let pet = model.pet
        let head = pet.headerName
        // Upstream shrinks the title rather than let a long name run off the
        // narrow top of the round panel.
        let size = head.count <= 11 ? 3 : 2
        ctx.gfxTextCentered(head, size == 3 ? 34 : 40, size, TPDexAccent(pet.speciesId))
        if !pet.nick.isEmpty {
            ctx.gfxTextCentered("(\(pet.speciesName))", 64, 2, UI.track)
        }

        if let sprite = model.sprite, let a = sprite[.idle],
           let img = sprite.image(.idle, frame: TPSprite.frameIndex(a, elapsedMs: now, loop: true)) {
            let s = sprite.scale(for: a, max: 4)
            let w = CGFloat(a.w * s), h = CGFloat(a.h * s)
            ctx.draw(Image(decorative: img, scale: 1).interpolation(.none),
                     in: CGRect(x: TP.cx - w / 2,
                                y: 206 - CGFloat((a.base > 0 ? a.base : a.h) * s),
                                width: w, height: h))
        }

        drawFlame(ctx, x: 138, y: 224)
        ctx.gfxText(pet.streakLine, 162, TP.textTop(centeredOn: 224 + 9, size: 2), 2, UI.ink)
        drawCardStat(ctx, y: 258, label: pet.bondLabel, value: UInt16(pet.bond),
                     maxBar: 100, color: rgb565(0xd4, 0x52, 0x7e))
        ctx.gfxTextCentered(pet.infoLine, 296, 2, UI.ink)
        ctx.gfxTextCentered(pet.renameHint, 332, 2, UI.track)
    }

    // MARK: - Personality / Daily / Box
    // Ported from ShadowEnemyx/TamaPoke ("TamaPoke — Expanded"), a separate
    // community fork socquique's own README links to -- not from the
    // upstream/ submodule. See upstream-expanded/README.md.

    /// personalityKind: 0 balanced, 1 playful, 2 brave, 3 calm, 4 lazy.
    private func personalityColor(_ kind: Int) -> UInt16 {
        switch kind {
        case 1:  return UI.barWarn   // playful
        case 2:  return UI.barBad    // brave
        case 3:  return 0x4C98       // calm
        case 4:  return 0xB3C8       // lazy
        default: return UI.barOK     // balanced
        }
    }

    private func renderCardPersonality(_ ctx: GraphicsContext) {
        let pet = model.pet
        let col = personalityColor(pet.personalityKind)
        ctx.gfxTextCentered(pet.personalityTitle, 44, 3, UI.ink)

        // Both lines sit higher in the box than upstream's y values: gfxText's
        // y is the top of a line box that is much taller here than the bitmap
        // font's, so the original offsets pushed the hint out the bottom edge.
        ctx.fillRoundRect(62, 86, 342, 70, 16, col)
        let name = pet.personalityName
        let nameSize = name.count <= 10 ? 3 : 2
        ctx.gfxTextCentered(name, nameSize == 3 ? 92 : 98, nameSize, UI.bgDay)
        ctx.gfxTextCentered(pet.personalityHint, 126, 2, UI.bgDay)

        drawCardStat(ctx, y: 182, label: pet.bondLabel, value: UInt16(pet.bond),
                     maxBar: 100, color: rgb565(0xd4, 0x52, 0x7e))
        drawCardStat(ctx, y: 220, label: TPBarLabel(1), value: UInt16(pet.joy),
                     maxBar: 100, color: UI.barWarn)

        // Upstream's GFX bitmap font is much more compact vertically than the
        // system monospaced font this draws with, so these two lines (12px
        // apart in the original) collide at size 2; the age line drops to
        // size 1 and the gap widens well past what the original needed.
        ctx.gfxTextCentered(pet.personalityAgeLine, 246, 1, UI.track)
        ctx.gfxTextCentered(pet.recordsTitle, 268, 2, UI.ink)
        drawPersonalityRecord(ctx, x: 52,  y: 294, label: pet.ballRecordLabel,  value: pet.gameHigh,  color: UI.barOK)
        drawPersonalityRecord(ctx, x: 178, y: 294, label: pet.catchRecordLabel, value: pet.catchHigh, color: UI.barWarn)
        drawPersonalityRecord(ctx, x: 304, y: 294, label: pet.memoRecordLabel,  value: pet.memoHigh,  color: 0x4C98)
        drawPersonalityRecord(ctx, x: 52,  y: 334, label: pet.cleanRecordLabel, value: pet.cleanHigh, color: UI.barOK)
        drawPersonalityRecord(ctx, x: 178, y: 334, label: pet.typeRecordLabel,  value: pet.typeHigh,  color: 0xF3B7)
        drawPersonalityRecord(ctx, x: 304, y: 334, label: pet.battleTitle,      value: pet.bestBattleStreak, color: UI.barBad)
    }

    /// Port of `drawPersonalityRecord`: a small bordered box, label top-left,
    /// number bottom-right.
    private func drawPersonalityRecord(_ ctx: GraphicsContext, x: CGFloat, y: CGFloat,
                                       label: String, value: UInt16, color: UInt16) {
        ctx.fillRoundRect(x, y, 118, 34, 8, UI.white)
        ctx.drawRoundRect(x, y, 118, 34, 8, color)
        // The label (size 1) and the number (size 2) don't share a line box
        // height, so the old shared `y+6` top looked centred for the number
        // but left the label riding noticeably high above it -- visible as
        // the two mismatched baselines the Korean screenshots surfaced (see
        // kor_patch/FEASIBILITY.ko.md), though the mismatch was in the
        // original English layout too, just harder to notice there. Centring
        // each independently within the 34-tall box fixes both at once.
        ctx.gfxText(label, x + 10, TP.textTop(centeredOn: y + 17, size: 1), 1, color)
        // Upstream puts the number at y+14, where its 16px-tall bitmap glyphs
        // still clear the 34px box. The system font's size-2 line box is ~26px,
        // so the same offset hangs it out the bottom; centring it in the box
        // instead (below) fixes that the same way the label's centring does.
        let num = "\(value)"
        ctx.gfxText(num, x + 118 - 12 - ctx.gfxTextWidth(num, 2),
                    TP.textTop(centeredOn: y + 17, size: 2), 2, UI.ink)
    }

    private func dailyGoalColor(_ kind: Int) -> UInt16 {
        switch kind {
        case 1:  return UI.barWarn                    // play
        case 2:  return UI.barBad                      // battle
        case 3:  return UI.barOK                        // catch
        case 4:  return 0x4C98                          // memo
        default: return rgb565(0xd4, 0x52, 0x7e)        // care
        }
    }

    private func renderCardDaily(_ ctx: GraphicsContext) {
        let pet = model.pet
        pet.ensureDailyGoals()
        ctx.gfxTextCentered(pet.dailyTitle, 44, 3, UI.ink)
        ctx.gfxTextCentered(pet.dayPhaseLabel, 78, 1, UI.track)

        var done = 0
        for i in 0..<pet.dailyGoalCount {
            drawDailyGoalRow(ctx, y: 104 + CGFloat(i) * 70, index: i)
            if pet.dailyGoalComplete(at: i) { done += 1 }
        }
        ctx.gfxTextCentered(pet.dailyRewardLine, 324, 2,
                            done == pet.dailyGoalCount ? UI.barOK : UI.track)
    }

    /// Port of `drawDailyGoalRow`: a filled pill once complete, outline until
    /// then, with a checkmark once done.
    private func drawDailyGoalRow(_ ctx: GraphicsContext, y: CGFloat, index: NSInteger) {
        let pet = model.pet
        let done = pet.dailyGoalComplete(at: index)
        let col = dailyGoalColor(pet.dailyGoalKind(at: index))
        ctx.fillRoundRect(58, y, 350, 52, 12, done ? col : UI.white)
        ctx.drawRoundRect(58, y, 350, 52, 12, col)
        let rowTextY = TP.textTop(centeredOn: y + 26, size: 2)
        ctx.gfxText(pet.dailyGoalLabel(at: index), 82, rowTextY, 2, done ? UI.bgDay : UI.ink)

        let progress = pet.dailyGoalProgress(at: index)
        let target = pet.dailyGoalTarget(at: index)
        if done {
            ctx.gfxText(pet.doneText, 286, rowTextY, 2, UI.bgDay)
            ctx.fillCircle(374, y + 26, 12, UI.bgDay)
            ctx.gfxText("v", 368, rowTextY, 2, col)
        } else {
            ctx.gfxText("\(progress)/\(target)", 286, rowTextY, 2, UI.ink)
        }
    }

    private func renderCardBox(_ ctx: GraphicsContext) {
        let pet = model.pet
        let rows = 5
        let pages = pet.boxPageCount(withRowsPerPage: rows)
        if boxPage >= pages { boxPage = max(0, pages - 1) }

        // Left-aligned rather than upstream's centred title: centring it
        // collides with "CAUGHT x/N" below, which is also left-aligned at
        // x=72 -- upstream can afford both centred (title) and left-aligned
        // (count) this close together because its bitmap font is far more
        // compact than the system font this draws with.
        ctx.gfxText(pet.boxTitle, 72, 34, 3, UI.ink)

        let sort = pet.boxSortLabel
        ctx.fillRoundRect(302, 62, 106, 28, 9, UI.white)
        ctx.drawRoundRect(302, 62, 106, 28, 9, UI.ink)
        ctx.gfxTextCentered2(sort, 302, 106, TP.textTop(centeredOn: 62 + 14, size: 1), 1, UI.ink)

        // caughtCountLine/knownCountLine share the same x as
        // renderCardPersonality's age/records pair, and the same fix: the
        // second (smaller, secondary) line drops to size 1 for clearance.
        ctx.gfxText(pet.caughtCountLine, 72, 74, 2, UI.ink)
        ctx.gfxText(pet.knownCountLine, 72, 100, 1, UI.track)
        ctx.gfxText(pet.dexGoalLine, 258, 100, 1, UI.track)

        if pet.caughtCount == 0 {
            ctx.fillRoundRect(82, 178, 302, 72, 16, UI.white)
            ctx.drawRoundRect(82, 178, 302, 72, 16, UI.track)
            ctx.gfxTextCentered(pet.noCatchesText, 207, 2, UI.track)
            return
        }

        for i in 0..<rows {
            let dex = pet.boxDex(at: boxPage * rows + i)
            guard dex > 0 else { break }
            let y = 122 + CGFloat(i) * 42
            let raised = pet.isRegistered(dex)
            ctx.fillRoundRect(58, y, 350, 34, 9, UI.white)
            ctx.drawRoundRect(58, y, 350, 34, 9, TPDexAccent(dex))
            let name = String(format: "#%03d %@", dex, TPDexName(dex))
            // Was `name.count <= 16`: a Korean name can be well under 16
            // characters and still overrun this budget at 1.44x/glyph, so
            // this checks the actual rendered width at size 2 against the
            // same ~192px budget 16 ASCII characters at size 2 used to imply.
            let nameFits = ctx.gfxTextWidth(name, 2) <= 192
            ctx.gfxText(name, 72, y + (nameFits ? 7 : 5), nameFits ? 2 : 1, UI.ink)
            // Type sits right-aligned in the row rather than under the name
            // (the fork stacks them, but the row reads cleaner split
            // left/right); RAISED stacks under the type when both apply.
            let type = pet.typeText(forDex: dex)
            let tx = 394 - ctx.gfxTextWidth(type, 1)
            if raised {
                ctx.gfxText(type, tx, y + 6, 1, pet.typeColor(forDex: dex))
                let rm = pet.raisedMarkText
                ctx.gfxText(rm, 394 - ctx.gfxTextWidth(rm, 1), y + 19, 1, UI.barOK)
            } else {
                ctx.gfxText(type, tx, y + 11, 1, pet.typeColor(forDex: dex))
            }
        }

        // Pagination sits at 330, not upstream's 348: at 348 the 38-tall
        // buttons ran under the card's page-dot row.
        let prevOn = boxPage > 0
        let nextOn = boxPage + 1 < pages
        ctx.fillRoundRect(76, 330, 94, 38, 11, prevOn ? UI.track : 0xE71C)
        ctx.fillRoundRect(296, 330, 94, 38, 11, nextOn ? UI.track : 0xE71C)
        ctx.gfxText("<", 111, 339, 3, UI.bgDay)
        ctx.gfxText(">", 331, 339, 3, UI.bgDay)
        ctx.gfxTextCentered(pet.pageLine(forPage: boxPage + 1, count: pages), 342, 2, UI.track)
    }

    private func renderCardStats(_ ctx: GraphicsContext) {
        let pet = model.pet
        ctx.gfxTextCentered(pet.battleTitle, 48, 3, UI.ink)
        drawCardStat(ctx, y: 118, label: pet.statLabel(0), value: pet.atkStat,
                     maxBar: 260, color: UI.barBad)
        drawCardStat(ctx, y: 160, label: pet.statLabel(1), value: pet.defStat,
                     maxBar: 260, color: 0x4C98)
        drawCardStat(ctx, y: 202, label: pet.statLabel(2), value: pet.speStat,
                     maxBar: 260, color: UI.barWarn)
        drawCardStat(ctx, y: 244, label: pet.statLabel(3), value: UInt16(pet.weight),
                     maxBar: 100, color: 0xB3C8)

        // Win/loss/streak record and the wild-battle button are ported from
        // ShadowEnemyx/TamaPoke ("Expanded") -- see upstream-expanded/README.md.
        // Dropped to size 1 for the same reason as Personality's age line and
        // Box's counts: the system font needs more vertical room than
        // upstream's bitmap font did for text this close to the row above.
        ctx.gfxText(pet.battleRecordLine, 74, 272, 1, UI.ink)
        ctx.gfxText(pet.battleStreakLine, 210, 272, 1, UI.ink)
        ctx.gfxText(pet.battleBestLine, 334, 272, 1, UI.ink)

        let wb = TP.wildBattleBtn
        ctx.fillRoundRect(wb.minX, wb.minY, wb.width, wb.height, 11, 0x4C98)
        ctx.gfxTextCentered2(pet.wildBattleText, wb.minX, wb.width,
                             TP.textTop(centeredOn: wb.midY, size: 2), 2, UI.bgDay)

        let b = TP.trainBtn
        ctx.fillRoundRect(b.minX, b.minY, b.width, b.height, 11, UI.barBad)
        ctx.gfxTextCentered2(pet.trainButtonText, b.minX, b.width,
                             TP.textTop(centeredOn: b.midY, size: 2), 2, UI.bgDay)
    }

    private func renderCardMedals(_ ctx: GraphicsContext) {
        let pet = model.pet
        ctx.gfxTextCentered(pet.medalsLine, 48, 3, UI.ink)
        for i in 0..<pet.medalCount {
            let x = 28 + CGFloat(i % 2) * 206
            let y = 104 + CGFloat(i / 2) * 54
            let got = pet.hasMedal(at: i)
            ctx.fillRoundRect(x, y, 196, 44, 10, got ? UI.barOK : UI.track)
            let rowTextY = TP.textTop(centeredOn: y + 22, size: 2)
            if got {
                ctx.fillCircle(x + 22, y + 22, 11, UI.bgDay)
                ctx.gfxText("v", x + 16, rowTextY, 2, UI.barOK)
            }
            ctx.gfxText(pet.medalDescription(at: i), x + 44, rowTextY, 2,
                        got ? UI.bgDay : 0x8410)
        }
    }

    private func renderCardProgress(_ ctx: GraphicsContext) {
        let pet = model.pet
        ctx.gfxTextCentered(pet.progressTitle, 44, 3, UI.ink)

        let lv = pet.levelLine
        ctx.gfxText(lv, TP.cx - ctx.gfxTextWidth(lv, 5) / 2, 86, 5, UI.ink)

        let bx: CGFloat = 93, bw: CGFloat = 280, by: CGFloat = 158, bh: CGFloat = 22
        ctx.fillRoundRect(bx, by, bw, bh, 6, UI.track)
        let fw = (bw - 4) * CGFloat(pet.minutesIntoLevel) / CGFloat(pet.minutesPerLevel)
        if fw > 0 { ctx.fillRoundRect(bx + 2, by + 2, fw, bh - 4, 5, UI.barOK) }
        ctx.gfxTextCentered(pet.nextLevelLine, by + 32, 2, UI.ink)

        ctx.gfxTextCentered(pet.evolutionLabel, 230, 2, UI.track)
        let evoColor: UInt16
        switch pet.evolutionStatusKind {
        case 1:  evoColor = UI.barOK
        case 2:  evoColor = UI.barBad
        default: evoColor = UI.ink
        }
        ctx.gfxTextCentered(pet.evolutionStatus, 256, 2, evoColor)
        ctx.gfxTextCentered(pet.mistakesLine, 312, 2,
                            pet.careMistakes > 0 ? UI.barBad : UI.ink)
    }

    // MARK: - Expedition
    // Ported from ShadowEnemyx/TamaPoke ("TamaPoke — Expanded"), a separate
    // community fork -- not from the upstream/ submodule. See
    // upstream-expanded/README.md.

    private func renderCardExpedition(_ ctx: GraphicsContext) {
        let pet = model.pet
        ctx.gfxTextCentered(pet.expeditionTitle, 42, 3, UI.ink)

        if pet.expeditionReady {
            ctx.gfxTextCentered(pet.expeditionFoundLine, 78, 2, UI.barOK)
            ctx.fillRoundRect(98, 98, 270, 48, 11, UI.barOK)
            ctx.gfxTextCentered(pet.expeditionClaimText, TP.textTop(centeredOn: 98 + 24, size: 2), 2, UI.bgDay)
        } else if pet.expeditionActive {
            ctx.gfxTextCentered(pet.expeditionBackInLine, 86, 3, 0x4C98)
            ctx.gfxTextCentered(pet.expeditionWaitText, 118, 1, UI.track)
        } else {
            let xs: [CGFloat] = [50, 180, 310]
            let cols: [UInt16] = [UI.barOK, 0x4C98, UI.barBad]
            for i in 0..<3 {
                let available = pet.expeditionCanStart(i)
                ctx.fillRoundRect(xs[i], 94, 106, 54, 9, available ? cols[i] : UI.track)
                ctx.gfxTextCentered2(pet.expeditionDurationLabel(i), xs[i], 106, 108, 2, UI.bgDay)
                ctx.gfxTextCentered2(pet.expeditionCostLabel(i), xs[i], 106, 134, 1, UI.bgDay)
            }
            if pet.expeditionInventoryFull {
                ctx.gfxTextCentered(pet.expeditionInventoryFullText, 78, 1, UI.barBad)
            } else if pet.energy < 12 {
                ctx.gfxTextCentered(pet.expeditionNeedEnergyText, 78, 1, UI.barBad)
            }
        }

        // A few units lower than upstream's spacing: the system font needs more
        // clearance below the title than the bitmap font did (same fix as the
        // other card pages -- see e.g. renderCardBox).
        ctx.gfxTextCentered(pet.inventoryTitle, 172, 2, UI.ink)
        drawExpeditionItem(ctx, x: 50, y: 204, index: 0)
        drawExpeditionItem(ctx, x: 244, y: 204, index: 1)
        drawExpeditionItem(ctx, x: 50, y: 268, index: 2)
        drawExpeditionItem(ctx, x: 244, y: 268, index: 3)

        if expeditionTrainChoiceOpen { renderExpeditionTrainChoice(ctx) }
    }

    private func drawExpeditionItem(_ ctx: GraphicsContext, x: CGFloat, y: CGFloat, index: NSInteger) {
        let pet = model.pet
        let w: CGFloat = 172, h: CGFloat = 54
        let count = pet.expeditionItemCount(index)
        let col = pet.expeditionItemColor(index)
        ctx.fillRoundRect(x, y, w, h, 9, count > 0 ? UI.white : 0xE4E7)
        ctx.drawRoundRect(x, y, w, h, 9, count > 0 ? col : UI.track)
        ctx.fillCircle(x + 22, y + 27, 12, count > 0 ? col : UI.track)
        // Flagged twice now: size 1 read as illegibly small ("글씨 너무 작아서
        // 안 보임"), but snapping straight from size 2 to size 1 whenever a
        // label ran into the "x{count}" column overcorrected the other way
        // -- every non-Korean language's item names are long enough to miss
        // the 94px gap at size 2 (already-shortened Korean names clear it
        // easily), so they all fell to size 1 while Korean stayed at size 2
        // ("한글은 글씨 크기 아주 좋은데, 영어랑 다른 언어는 글씨 크기가 너무
        // 작아"). Shrinking continuously to whatever point size actually
        // clears the gap -- as low as 20pt (size 2), never below 10pt
        // (size 1) -- means a label a few points over the budget only
        // shrinks a few points, not a whole step.
        let label = pet.expeditionItemLabel(index)
        let labelPt = ctx.gfxFitPointSize(label, maxPt: 20, minPt: 10, budget: 94)
        ctx.gfxText(label, x + 42, y + 16, pt: labelPt, count > 0 ? UI.ink : UI.track)
        ctx.gfxText("x\(count)", x + 136, y + 29, 2, count > 0 ? UI.ink : UI.track)
    }

    private func renderExpeditionTrainChoice(_ ctx: GraphicsContext) {
        let pet = model.pet
        ctx.fillRoundRect(58, 118, 350, 190, 14, UI.white)
        ctx.drawRoundRect(58, 118, 350, 190, 14, UI.ink)
        ctx.gfxTextCentered(pet.trainChoiceTitle, 136, 2, UI.ink)

        let cols: [UInt16] = [UI.barBad, 0x4C98, UI.barWarn]
        for i in 0..<3 {
            let x: CGFloat = 74 + CGFloat(i) * 108
            let usable = pet.trainStatUsable(i)
            ctx.fillRoundRect(x, 172, 102, 66, 9, usable ? cols[i] : UI.track)
            ctx.gfxTextCentered2(pet.trainStatLabel(i), x, 102, 184, 2, UI.bgDay)
            if usable {
                ctx.gfxTextCentered2("+2", x, 102, 210, 1, UI.bgDay)
            } else {
                ctx.gfxTextCentered2(pet.trainMaxedText, x, 102, 210, 1, UI.bgDay)
            }
        }
        ctx.gfxTextCentered(pet.backHint, 268, 2, UI.track)
    }

    private func expeditionCardTap(_ p: CGPoint) {
        let pet = model.pet
        if expeditionTrainChoiceOpen {
            if p.y >= 172, p.y <= 238, p.x >= 74, p.x <= 398 {
                let stat = NSInteger((p.x - 74) / 108)
                if stat <= 2, pet.trainStatUsable(stat) {
                    pet.useTrainItem(stat)
                } else {
                    model.playSfx(.deny)
                }
                expeditionTrainChoiceOpen = false
                return
            }
            expeditionTrainChoiceOpen = false
            return
        }
        if p.y >= 396 { screen = .idle; return }

        if pet.expeditionReady {
            if p.x >= 98, p.x <= 368, p.y >= 98, p.y <= 146 {
                pet.claimExpedition()
                model.playSfx(.medal)
            }
            return
        }
        if !pet.expeditionActive, p.y >= 94, p.y <= 148 {
            let idx = p.x >= 50 && p.x <= 156 ? 0 : p.x >= 180 && p.x <= 286 ? 1 : p.x >= 310 && p.x <= 416 ? 2 : -1
            if idx >= 0, pet.expeditionCanStart(idx) {
                pet.startExpedition(idx)
                model.playSfx(.tap)
            } else {
                model.playSfx(.deny)
            }
            return
        }

        guard let item = expeditionItemAt(p) else { return }
        if item == 3 {   // train: opens the stat-choice modal instead of consuming directly
            guard pet.expeditionItemCount(3) > 0 else { model.playSfx(.deny); return }
            expeditionTrainChoiceOpen = true
            return
        }
        guard pet.expeditionItemCount(item) > 0 else { model.playSfx(.deny); return }
        pet.useExpeditionItem(item)
        model.playSfx(.tap)
    }

    private func expeditionItemAt(_ p: CGPoint) -> NSInteger? {
        guard (p.y >= 204 && p.y <= 258) || (p.y >= 268 && p.y <= 322) else { return nil }
        let left = p.x >= 50 && p.x <= 222
        let right = p.x >= 244 && p.x <= 416
        guard left || right else { return nil }
        let row: NSInteger = p.y >= 268 ? 1 : 0
        return row * 2 + (right ? 1 : 0)
    }

    // MARK: - Battle
    // Ported from ShadowEnemyx/TamaPoke ("TamaPoke — Expanded"), a separate
    // community fork -- not from the upstream/ submodule. See
    // upstream-expanded/README.md. Mirrors renderBattle/battleTap in that
    // fork's TamaPoke.ino; the turn engine itself (battle.h/battle.cpp) is
    // vendored, this is the Swift-facing rendering of it.

    private func renderBattle(_ ctx: GraphicsContext, now: UInt64) {
        let b = TPBattle.shared
        let ink = drawGameScene(ctx, now: now)

        ctx.gfxTextCentered(b.titleText, 34, 3, ink)

        let left = b.playerLabel, right = b.enemyLabel
        ctx.gfxText(left, 28, 82, 2, ink)
        let rightSize = ctx.gfxTextWidth(right, 2) <= 144 ? 2 : 1
        ctx.gfxText(right, 466 - 28 - ctx.gfxTextWidth(right, rightSize),
                   rightSize == 2 ? 82 : 88, rightSize, ink)

        drawBattleHpBar(ctx, x: 28, y: 110, cur: b.playerHp, max: b.playerMaxHp, color: UI.barOK)
        drawBattleHpBar(ctx, x: 288, y: 110, cur: b.enemyHp, max: b.enemyMaxHp, color: UI.barBad)
        let pet = model.pet
        ctx.gfxText(pet.typeText(forDex: pet.speciesId), 28, 130, 1, pet.typeColor(forDex: pet.speciesId))
        let enemyType = pet.typeText(forDex: b.wildDex)
        ctx.gfxText(enemyType, 438 - ctx.gfxTextWidth(enemyType, 1), 130, 1, pet.typeColor(forDex: b.wildDex))

        if !b.resolved {
            ctx.fillRoundRect(188, 102, 90, 32, 9, UI.track)
            ctx.gfxTextCentered2(b.runText, 188, 90, TP.textTop(centeredOn: 102 + 16, size: 2), 2, UI.bgDay)
        }
        if b.wildAlreadyCaught {
            // Drawn after the (resolved-gated) RUN button box so the marker
            // isn't painted over and hidden by it while the battle is still
            // in progress -- it used to only become visible once the battle
            // resolved and the RUN button stopped being drawn.
            ctx.drawIcon(TPIcon.food, 258, 108, scale: 1)   // small "already caught" marker
        }

        drawBattleSprite(ctx, dex: pet.speciesId, x: 142, now: now)
        drawBattleSprite(ctx, dex: b.wildDex, x: 328, now: now)

        if b.resolved {
            let res = b.resultText
            ctx.gfxText(res, TP.cx - ctx.gfxTextWidth(res, 4) / 2, 300, 4,
                       b.playerWon ? UI.barOK : UI.barBad)
            ctx.gfxTextCentered(b.roundsLine, 334, 2, ink)
            ctx.gfxTextCentered(b.damageLine, 356, 2, ink)
            if b.playerWon {
                if !b.rewardLine.isEmpty { ctx.gfxTextCentered(b.rewardLine, 378, 2, UI.barWarn) }
            } else if !b.closeChanceText.isEmpty {
                ctx.gfxTextCentered(b.closeChanceText, 378, 2, UI.barWarn)
            }
            if b.catchOffered, !b.catchDone {
                ctx.fillRoundRect(76, 396, 148, 52, 14, UI.barOK)
                ctx.fillRoundRect(242, 396, 148, 52, 14, UI.track)
                let claimTextY = TP.textTop(centeredOn: 396 + 26, size: 2)
                ctx.gfxTextCentered2(b.catchWildText, 76, 148, claimTextY, 2, UI.bgDay)
                ctx.gfxTextCentered2(b.leaveWildText, 242, 148, claimTextY, 2, UI.bgDay)
            } else {
                if b.catchDone, b.catchTried {
                    let msg = b.catchSuccess ? b.caughtOkText : b.escapedText
                    ctx.gfxTextCentered(msg, 378, 2, b.catchSuccess ? UI.barOK : UI.barBad)
                }
                ctx.fillRoundRect(118, 396, 230, 52, 14, UI.barOK)
                ctx.gfxTextCentered(b.okText, TP.textTop(centeredOn: 396 + 26, size: 3), 3, UI.bgDay)
            }
        } else {
            ctx.gfxText(b.roundLabel, 32, 318, 2, ink)
            let msg = b.battleMessage
            if !msg.isEmpty {
                ctx.gfxTextCentered(msg, 318, 2, ink)
                if b.lastEnemyDamage > 0 {
                    let eb = "-\(b.lastEnemyDamage)"
                    ctx.gfxTextCentered(eb, 340, 2, UI.barBad)
                }
            }
            if b.attackMenuOpen {
                ctx.fillRoundRect(74, 298, 150, 46, 12, UI.barBad)
                ctx.fillRoundRect(242, 298, 150, 46, 12, UI.barWarn)
                let menuTextY = TP.textTop(centeredOn: 298 + 23, size: 2)
                ctx.gfxTextCentered2(b.quickAttackText, 74, 150, menuTextY, 2, UI.bgDay)
                ctx.gfxTextCentered2(b.heavyAttackText, 242, 150, menuTextY, 2, UI.bgDay)
            }
            ctx.fillRoundRect(58, 358, 108, 58, 13, UI.barBad)
            ctx.fillRoundRect(179, 358, 108, 58, 13, 0x4C98)
            ctx.fillRoundRect(300, 358, 108, 58, 13, UI.barOK)
            let actionTextY = TP.textTop(centeredOn: 358 + 29, size: 2)
            ctx.gfxTextCentered2(b.attackText, 58, 108, actionTextY, 2, UI.bgDay)
            ctx.gfxTextCentered2(b.dodgeText, 179, 108, actionTextY, 2, UI.bgDay)
            ctx.gfxTextCentered2(b.restText, 300, 108, actionTextY, 2, UI.bgDay)
        }
    }

    private func drawBattleHpBar(_ ctx: GraphicsContext, x: CGFloat, y: CGFloat,
                                 cur: UInt16, max: UInt16, color: UInt16) {
        let w: CGFloat = 150
        let m = max == 0 ? 1 : max
        let fw = min(w * CGFloat(cur) / CGFloat(m), w)
        ctx.fillRoundRect(x, y, w, 14, 4, UI.track)
        if fw > 2 { ctx.fillRoundRect(x, y, fw, 14, 4, color) }
    }

    private func drawBattleSprite(_ ctx: GraphicsContext, dex: Int16, x: CGFloat, now: UInt64) {
        guard let sprite = TPSprite.load(dex: dex, shiny: false), let a = sprite[.idle],
              let img = sprite.image(.idle, frame: TPSprite.frameIndex(a, elapsedMs: now, loop: true))
        else { return }
        let s = sprite.scale(for: a, max: 3)
        let w = CGFloat(a.w * s), h = CGFloat(a.h * s)
        ctx.draw(Image(decorative: img, scale: 1).interpolation(.none),
                 in: CGRect(x: x - w / 2, y: 286 - CGFloat((a.base > 0 ? a.base : a.h) * s),
                           width: w, height: h))
    }

    private func battleTap(_ p: CGPoint) {
        let b = TPBattle.shared
        if b.resolved {
            if b.catchOffered, !b.catchDone {
                if p.x >= 76, p.x <= 224, p.y >= 392, p.y <= 448 {
                    b.tryCatch()
                    return
                }
                if p.x >= 242, p.x <= 390, p.y >= 392, p.y <= 448 {
                    b.leaveWild()
                    return
                }
                return
            }
            if p.x >= 118, p.x <= 348, p.y >= 392, p.y <= 454 {
                b.close()
                screen = battleReturnScreen
            }
            return
        }
        if b.attackMenuOpen {
            if p.x >= 66, p.x <= 232, p.y >= 292, p.y <= 352 { b.performQuickAttack(); return }
            if p.x >= 234, p.x <= 400, p.y >= 292, p.y <= 352 { b.performHeavyAttack(); return }
            b.closeAttackMenu()
            return
        }
        if p.x >= 184, p.x <= 282, p.y >= 100, p.y <= 136 {
            b.close()
            screen = battleReturnScreen
            return
        }
        if p.x >= 46, p.x <= 174, p.y >= 344, p.y <= 428 {
            b.openAttackMenu()
        } else if p.x >= 169, p.x <= 297, p.y >= 344, p.y <= 428 {
            b.performDodge()
        } else if p.x >= 292, p.x <= 420, p.y >= 344, p.y <= 428 {
            b.performRest()
        }
    }

    /// Upstream's `drawCardStat`: label, value and a proportional bar.
    private func drawCardStat(_ ctx: GraphicsContext, y: CGFloat, label: String,
                              value: UInt16, maxBar: UInt16, color: UInt16) {
        let barX: CGFloat = 150, bw: CGFloat = 160, barY = y + 2, barH: CGFloat = 11
        // Upstream draws both labels at `y` and the bar at `y + 2`; with its
        // 16px bitmap glyphs against an 11px bar that reads as centred. The
        // system font's size-2 line box is 26px, so the same y put the text's
        // centre 5.5px below the bar's -- every stat row looked like it sagged.
        let textY = TP.textTop(centeredOn: barY + barH / 2, size: 2)
        // Right-aligned against the bar rather than parked at upstream's fixed
        // x=96: that left only 54px, which 3-4 Latin capitals clear but a
        // 3-syllable Korean label ("유대감") fills completely, leaving it
        // touching the bar. Aligning to the bar keeps the gap in any language.
        ctx.gfxText(label, barX - 10 - ctx.gfxTextWidth(label, 2), textY, 2, UI.ink)
        ctx.gfxText("\(value)", 330, textY, 2, UI.ink)
        let fw = min(CGFloat(value) * bw / CGFloat(maxBar), bw)
        ctx.fillRoundRect(barX, barY, bw, barH, 3, UI.track)
        if fw > 2 { ctx.fillRoundRect(barX, barY, fw, barH, 3, color) }
    }

    /// The little streak flame, drawn as two stacked triangles.
    private func drawFlame(_ ctx: GraphicsContext, x: CGFloat, y: CGFloat,
                           height h: CGFloat = 18) {
        ctx.fillTriangle(x + 8, y, x + 1, y + h, x + 15, y + h, UI.barBad)
        ctx.fillTriangle(x + 8, y + 7, x + 4, y + h, x + 12, y + h, UI.barWarn)
    }

    // MARK: - Pokedex

    /// Port of `renderGallery`. Upstream only redraws the grid when a page turns
    /// (`galleryDirty`) because repainting the panel is slow; here every frame is
    /// redrawn anyway, so that flag has no equivalent.
    private func renderGallery(_ ctx: GraphicsContext, now: UInt64) {
        ctx.fillRect(0, 0, TP.screen, TP.screen, UI.bgDay)
        ctx.fillCircle(TP.cx, TP.cy, 231, UI.bgDay)
        if galleryDetail != 0 {
            renderGalleryDetail(ctx, dex: galleryDetail, now: now)
        } else {
            renderGalleryGrid(ctx)
        }
    }

    /// Whether `dex` passes the active All/Raised/Caught filter. Port of
    /// `galleryDexVisible` from ShadowEnemyx/TamaPoke's fork -- see
    /// upstream-expanded/README.md.
    private func galleryDexVisible(_ dex: Int16) -> Bool {
        guard dex >= 1, dex <= TPDexCount() else { return false }
        switch galleryFilter {
        case 1:  return model.pet.isRegistered(dex)
        case 2:  return model.pet.isCaught(dex)
        default: return true
        }
    }

    private func galleryFilteredCount() -> Int {
        if galleryFilter == 0 { return Int(TPDexCount()) }
        var n = 0
        for dex in Int16(1)...TPDexCount() where galleryDexVisible(dex) { n += 1 }
        return n
    }

    /// The `index`-th dex number that passes the active filter, 0 when past
    /// the end of the filtered list.
    private func galleryDexAt(_ index: Int) -> Int16 {
        var i = index
        for dex in Int16(1)...TPDexCount() {
            guard galleryDexVisible(dex) else { continue }
            if i == 0 { return dex }
            i -= 1
        }
        return 0
    }

    private func galleryPageCount() -> Int {
        max(1, (galleryFilteredCount() + 15) / 16)
    }

    private func renderGalleryGrid(_ ctx: GraphicsContext) {
        let pet = model.pet
        // Same size-2-is-too-tall-for-a-12px-gap issue as the Personality
        // page (see renderCardPersonality) -- the R:/C: line drops to size 1.
        // Never went through the C string table like the rest of the UI does
        // (see kor_patch/FEASIBILITY.ko.md item 2.2) -- the other five
        // languages show this in English too, an existing gap rather than
        // something new to Korean, so only Korean is special-cased here
        // rather than adding a StrId for all six just to fix this one word.
        ctx.gfxTextCentered(Self.isDexKorean(Int(TPLanguage())) ? "도감" : "POKEDEX", 22, 3, UI.ink)
        ctx.gfxTextCentered(pet.raisedCaughtLine, 56, 1, UI.ink)
        // The whole title strip (y<46, see galleryTap) already closes the
        // grid on tap -- it just had no visible affordance saying so, unlike
        // every other screen's "tap: back" hint, so it read as if the dex
        // grid simply had no way back at all. A small "<" in the corner
        // reuses that existing hit area instead of needing a new button.
        ctx.gfxText("<", 20, 14, 2, UI.ink)

        let filters = [pet.filterAllText, pet.raisedMarkText, pet.caughtMarkText]
        for i in 0..<3 {
            let fx = 74 + CGFloat(i) * 106
            let selected = i == galleryFilter
            ctx.fillRoundRect(fx, 74, 96, 18, 6, selected ? UI.ink : UI.white)
            ctx.drawRoundRect(fx, 74, 96, 18, 6, UI.ink)
            let label = filters[i]
            ctx.gfxTextCentered2(label, fx, 96, TP.textTop(centeredOn: 74 + 9, size: 1), 1,
                                 selected ? UI.bgDay : UI.ink)
        }

        if galleryPage >= galleryPageCount() { galleryPage = 0 }
        for r in 0..<4 {
            for c in 0..<4 {
                let dex = galleryDexAt(galleryPage * 16 + r * 4 + c)
                if dex <= 0 { continue }
                let x = TP.galX + CGFloat(c) * TP.galCell
                let y = TP.galY + CGFloat(r) * TP.galCell
                let registered = pet.isRegistered(dex)
                let caught = pet.isCaught(dex)
                let known = registered || caught

                if let img = TPThumbs.shared.image(dex: dex, silhouette: !known),
                   let sz = TPThumbs.shared.size(dex: dex) {
                    drawThumb(ctx, img, size: sz, cellX: x, cellY: y, scale: 2)
                    if pet.isShinyRegistered(dex) {
                        ctx.gfxText("*", x + 62, y + 4, 2, UI.barWarn)
                    } else if caught && !registered {
                        ctx.gfxText("C", x + 60, y + 6, 1, UI.barWarn)
                    }
                } else {
                    // No atlas bundled: upstream falls back to the bare number.
                    ctx.gfxText("\(dex)", x + 24, y + 32, 2, UI.track)
                }
            }
        }

        let pages = galleryPageCount()
        if pages > 25 {
            // The full dex is 65 pages: one dot each would run off the
            // screen, so past what fits, show the page number instead.
            ctx.gfxTextCentered("\(galleryPage + 1)/\(pages)", 430, 1, UI.ink)
        } else {
            let dotsX = TP.cx - CGFloat(pages - 1) * 7
            for i in 0..<pages {
                let cx = dotsX + CGFloat(i) * 14
                if i == galleryPage {
                    ctx.fillCircle(cx, 436, 4, UI.ink)
                } else {
                    ctx.strokeCircle(cx, 436, 3, UI.ink)
                }
            }
        }
    }

    /// The dex detail view: a red POKeDEX masthead, the number and name on
    /// their own lines, and two pages -- the portrait with its type chips and
    /// how the species was obtained, then its dex entry. Swipe pages, tap to
    /// leave. This is a screen design rather than a port: the published
    /// firmware (socquique, and ShadowEnemyx on either branch) draws a single
    /// page with the number and name on one line and the types as plain text.
    private func renderGalleryDetail(_ ctx: GraphicsContext, dex: Int16, now: UInt64) {
        let pet = model.pet
        let registered = pet.isRegistered(dex)
        let caught = pet.isCaught(dex)
        // Catching a wild one reveals it just as raising it does -- keying the
        // reveal on `registered` alone hid the name and type of everything the
        // Box already lists.
        let known = registered || caught
        let shiny = pet.isShinyRegistered(dex)

        ctx.fillRect(0, 0, TP.screen, 64, Self.dexRed)
        ctx.gfxTextCentered("POKeDEX", 13, 3, UI.white)

        ctx.gfxTextCentered(String(format: "#%03d", dex), 78, 2, UI.track)
        let name = (known ? TPDexName(dex) : "???") + (known && shiny ? " *" : "")
        // Shrink rather than let a long name run off the narrow round panel,
        // the same rule the profile card's header uses. Measured rather than
        // counted, same reasoning as every other fit test on this screen.
        let nameSize = ctx.gfxTextWidth(name, 3) <= 216 ? 3 : 2
        ctx.gfxTextCentered(name, nameSize == 3 ? 104 : 110, nameSize, UI.ink)

        if galleryDetailPage == 0 {
            if known { drawTypeChips(ctx, dex: dex, y: 150) }
            drawDetailPortrait(ctx, dex: dex, known: known, shiny: shiny, now: now)
            if known { drawCryButton(ctx, dex: dex) }
            // How this one was obtained: raised, caught, or both -- they stack
            // when both apply, hence each line's y depending on the other.
            // Pushed down 18px from where they used to sit (342-based) to
            // leave the cry button (see drawCryButton) room above the dots.
            if registered {
                ctx.gfxTextCentered(pet.raisedMarkText, caught ? 384 : 396, 2, UI.barOK)
            }
            if caught {
                ctx.gfxTextCentered(pet.caughtMarkText, registered ? 406 : 396, 2, UI.barWarn)
            }
        } else {
            drawDexEntry(ctx, dex: dex, known: known)
        }

        // The entry page's panel is deep enough to push the dots down, which
        // is what the hardware does too -- they sit lower there than under
        // the portrait. Page 0's own dots dropped a further 18px (342 -> 360)
        // when the cry button was added above them.
        let dotsX = TP.cx - 13
        let dotsY: CGFloat = galleryDetailPage == 0 ? 360 : 396
        for i in 0..<2 {
            let cx = dotsX + CGFloat(i) * 26
            if i == galleryDetailPage { ctx.fillCircle(cx, dotsY, 5, UI.ink) }
            else { ctx.strokeCircle(cx, dotsY, 4, UI.ink) }
        }
        ctx.gfxTextCentered(pet.galleryBackText, 424, 2, UI.ink)
    }

    /// The masthead red. A new colour for a new element -- it has no upstream
    /// constant to match, so it is written out in components like the scene
    /// palette rather than as a bare 565 literal.
    private static let dexRed = rgb565(0xD8, 0x1F, 0x26)

    /// One small outlined pill per type, sized to its label and centred as a
    /// group -- the detail view's only splash of the species' own colour.
    private func drawTypeChips(_ ctx: GraphicsContext, dex: Int16, y: CGFloat) {
        let pet = model.pet
        // Built from the type ids, not by splitting typeText(forDex:)'s joined
        // string: each chip then carries its own type's colour, and a dual type
        // like Mr. Mime's PSY/FAIRY reads as two differently-coloured chips
        // rather than two in the primary's colour.
        let ids = [pet.type1(forDex: dex), pet.type2(forDex: dex)].filter { $0 != 0 }
        guard !ids.isEmpty else { return }
        let chips = ids.map { (label: pet.typeName(forType: $0), color: pet.typeColor(forType: $0)) }
        let gap: CGFloat = 10, h: CGFloat = 24
        let widths = chips.map { ctx.gfxTextWidth($0.label, 1) + 22 }
        let total = widths.reduce(0, +) + gap * CGFloat(chips.count - 1)
        var x = TP.cx - total / 2
        for (i, chip) in chips.enumerated() {
            ctx.fillRoundRect(x, y, widths[i], h, 7, UI.white)
            ctx.drawRoundRect(x, y, widths[i], h, 7, chip.color)
            ctx.gfxTextCentered2(chip.label, x, widths[i], y + 6, 1, chip.color)
            x += widths[i] + gap
        }
    }

    /// The animated sprite when its TPK2 file is present, else the thumbnail
    /// atlas, else nothing -- in colour once known, a silhouette until then.
    private func drawDetailPortrait(_ ctx: GraphicsContext, dex: Int16,
                                    known: Bool, shiny: Bool, now: UInt64) {
        if let sprite = TPSprite.load(dex: dex, shiny: shiny),
           let a = sprite[.idle],
           let img = sprite.image(.idle, frame: TPSprite.frameIndex(
               a, elapsedMs: known ? now : 0, loop: true)) {
            // max 4, not the profile card's 6: the masthead and the chips above
            // leave a shorter band here than the old single-page layout had.
            let s = sprite.scale(for: a, max: 4)
            let w = CGFloat(a.w * s), h = CGFloat(a.h * s)
            let baseline: CGFloat = 318
            let top = min(baseline - CGFloat((a.base > 0 ? a.base : a.h) * s),
                          baseline - h)
            let rect = CGRect(x: TP.cx - w / 2, y: max(top, 186), width: w, height: h)
            if known {
                ctx.draw(Image(decorative: img, scale: 1).interpolation(.none), in: rect)
            } else {
                // Silhouette: stencil the sprite's shape in ink.
                ctx.drawSilhouette(img, in: rect, UI.ink)
            }
        } else if let img = TPThumbs.shared.image(dex: dex, silhouette: !known),
                  let sz = TPThumbs.shared.size(dex: dex) {
            drawThumb(ctx, img, size: sz, cellX: TP.cx - TP.galCell, cellY: 196, scale: 4)
        }
    }

    /// The cry preview control: a capsule track that fills with the
    /// masthead's own red as the clip plays, reusing drawBars' track/fill
    /// idiom rather than inventing a new bar style. Sits between the
    /// portrait and the page dots -- see the callers below for the spacing
    /// that made room for it. Hidden entirely when this species has no cry
    /// file installed -- see hasCry's guard in both this and galleryTap.
    private static let cryButtonRect = CGRect(x: TP.cx - 75, y: 326, width: 150, height: 20)

    private func drawCryButton(_ ctx: GraphicsContext, dex: Int16) {
        guard TPCryPlayer.shared.hasCry(dex: dex) else { return }
        let r = Self.cryButtonRect
        let radius = r.height / 2
        ctx.fillRoundRect(r.minX, r.minY, r.width, r.height, radius, UI.white)
        ctx.drawRoundRect(r.minX, r.minY, r.width, r.height, radius, UI.ink)

        let progress = TPCryPlayer.shared.progress(forDex: dex)
        if let progress, progress > 0 {
            let fw = (r.width - 4) * CGFloat(progress)
            ctx.fillRoundRect(r.minX + 2, r.minY + 2, fw, r.height - 4, radius - 2, Self.dexRed)
        }

        // The icon sits in its own circle at the capsule's left end rather
        // than directly on the (sometimes red) track, so it stays legible
        // whether or not the gauge has reached that far yet.
        let iconCx = r.minX + radius, iconCy = r.midY
        let playing = progress != nil
        ctx.fillCircle(iconCx, iconCy, radius - 2, playing ? Self.dexRed : UI.ink)
        if playing {
            ctx.fillRect(iconCx - 4, iconCy - 5, 3, 10, UI.white)
            ctx.fillRect(iconCx + 1, iconCy - 5, 3, 10, UI.white)
        } else {
            ctx.fillTriangle(iconCx - 3, iconCy - 5, iconCx - 3, iconCy + 5, iconCx + 5, iconCy, UI.white)
        }
    }

    /// Page two: the species' dex entry, wrapped inside a bordered panel.
    private func drawDexEntry(_ ctx: GraphicsContext, dex: Int16, known: Bool) {
        // Sized so every dex entry fits at size 2 without shrinking: the panel
        // runs from just under the name down to just above the dots, which sit
        // lower on this page than on the portrait one to make room.
        let x: CGFloat = 50, y: CGFloat = 146, w: CGFloat = 366, h: CGFloat = 236
        ctx.fillRoundRect(x, y, w, h, 12, UI.white)
        ctx.drawRoundRect(x, y, w, h, 12, UI.ink)

        guard known, let text = TPDexEntryText.shared.entry(dex: dex) else {
            // Nothing to show: not discovered yet, or no entry text installed.
            // See TPDexEntryText for where the text is expected to come from.
            let msg = known ? TPDexEntryText.shared.missingText : "???"
            ctx.gfxTextCentered(msg, TP.textTop(centeredOn: y + h / 2, size: 2), 2, UI.track)
            return
        }

        let pad: CGFloat = 14
        let usableW = w - 2 * pad, usableH = h - 2 * pad
        // Real dex entries run anywhere from one short line to several dozen
        // words (Gen 2-3's are noticeably longer than Gen 1's), and the box
        // is a fixed size -- so, same shrink-to-fit the header name and title
        // already do elsewhere on this screen, size 2 is tried first and only
        // dropped to size 1 if it would actually overflow, rather than always
        // picking one size and letting long entries run past the border.
        // See TP.lineHeight for the line-box height this stacks lines by.
        // Line width is measured for real (not assumed from a character
        // count) so this wraps correctly in every language, and Korean wraps
        // character-by-character rather than by word -- see TPDexEntryText.wrap.
        // Slots 6 ("KR") and 7 ("kr") both show Korean dex text -- see
        // TPDexEntryText.langCodeForSlot.
        let byCharacter = Int(TPLanguage()) >= 6
        func layout(size: Int) -> (lines: [String], lineH: CGFloat) {
            (TPDexEntryText.wrap(text, maxWidth: usableW, byCharacter: byCharacter) {
                ctx.gfxTextWidth($0, size)
            }, TP.lineHeight(size))
        }

        var size = 2
        var (lines, lineH) = layout(size: size)
        if CGFloat(lines.count) * lineH > usableH {
            size = 1
            (lines, lineH) = layout(size: size)
        }
        // Longer than even size 1 fits (a handful of the wordiest Gen 2-3
        // entries): clip rather than spill out of the box, same call this
        // port already makes for a gallery name too long to show in full.
        if CGFloat(lines.count) * lineH > usableH {
            lines = Array(lines.prefix(max(1, Int(usableH / lineH))))
        }

        var ty = y + max(pad, (usableH - CGFloat(lines.count) * lineH) / 2 + pad)
        for line in lines {
            ctx.gfxTextCentered(line, ty, size, UI.ink)
            ty += lineH
        }
    }

    /// Upstream's `drawThumb`: centre the thumbnail inside a grid cell.
    private func drawThumb(_ ctx: GraphicsContext, _ img: CGImage, size: (w: Int, h: Int),
                           cellX: CGFloat, cellY: CGFloat, scale: Int) {
        let w = CGFloat(size.w * scale), h = CGFloat(size.h * scale)
        ctx.draw(Image(decorative: img, scale: 1).interpolation(.none),
                 in: CGRect(x: cellX + (TP.galCell - w) / 2,
                            y: cellY + (TP.galCell - h) / 2,
                            width: w, height: h))
    }

    // Upstream picks between three starters on one screen. This build offers
    // three generations' worth, so it keeps upstream's three-at-a-time screen
    // and pages it: one trio per page, swiped like the stat card, headed by
    // which generation you are looking at. Rows stay inside y 96..386 because
    // the round panel's corners are cut -- at y 440 only ~107px of width is
    // left. kStarterDex is in dex order, which is why page N is simply gen N+1.
    private static let starterRowsPerPage = 3
    private static let starterRowH: CGFloat = 72
    private static let starterRowGap: CGFloat = 14
    private static func starterRowY(_ row: Int) -> CGFloat {
        120 + CGFloat(row) * (starterRowH + starterRowGap)
    }
    private static var starterPageCount: Int {
        max(1, (Int(TPStarterCount()) + starterRowsPerPage - 1) / starterRowsPerPage)
    }
    // The starter picker is the one screen a fresh install always shows
    // before Settings (and its language pill) is even reachable -- without
    // a language control here, a Korean-reading user's very first choice
    // is stuck with English names no matter what they later switch to,
    // since chooseStarter() only ever runs once (registeredCount() == 0).
    private static let starterLangPill = CGRect(x: 300, y: 78, width: 96, height: 26)

    private func renderStarterSelect(_ ctx: GraphicsContext) {
        ctx.fillRect(0, 0, TP.screen, TP.screen, UI.bgDay)
        ctx.fillCircle(TP.cx, TP.cy, 231, UI.bgDay)
        ctx.gfxTextCentered(TPChooseStarterTitle(), 56, 2, UI.ink)

        let l = Self.starterLangPill
        ctx.fillRoundRect(l.minX, l.minY, l.width, l.height, 8, UI.white)
        ctx.drawRoundRect(l.minX, l.minY, l.width, l.height, 8, UI.ink)
        let lp = "\(Self.langCodes[Int(TPLanguage())]) >"
        ctx.gfxText(lp, l.minX + (l.width - ctx.gfxTextWidth(lp, 1)) / 2,
                    TP.textTop(centeredOn: l.midY, size: 1), 1, UI.ink)
        // Same reasoning as the "POKEDEX" header above: Korean-only special
        // case rather than a new StrId, since the other languages already
        // show this in English and that gap is pre-existing, not new here.
        let genLabel = Self.isDexKorean(Int(TPLanguage()))
            ? "\(starterPage + 1)세대" : "GEN \(starterPage + 1)"
        ctx.gfxTextCentered(genLabel, 92, 2, UI.track)

        let first = starterPage * Self.starterRowsPerPage
        let last = min(first + Self.starterRowsPerPage, Int(TPStarterCount()))
        // Rows first, contents second: a thumbnail is taller than the shorter
        // row and overhangs it slightly, and drawing each row complete in turn
        // let the next row's fill clip the previous one's sprite.
        for slot in first..<last {
            let accent = TPDexAccent(TPStarterDex(slot))
            let ry = Self.starterRowY(slot - first)
            ctx.fillRoundRect(70, ry, 326, Self.starterRowH, 12, lerp565(accent, UI.white, 6, 8))
            ctx.drawRoundRect(70, ry, 326, Self.starterRowH, 12, accent)
        }
        for slot in first..<last {
            let dex = TPStarterDex(slot)
            let ry = Self.starterRowY(slot - first)
            // Upstream shows each starter's thumbnail beside its name, which is
            // why the name is offset rather than centred. Absent (no atlas
            // bundled) the row is still just a labelled button.
            if let img = TPThumbs.shared.image(dex: dex, silhouette: false),
               let sz = TPThumbs.shared.size(dex: dex) {
                // drawThumb centres inside a galCell-tall box, so offsetting by
                // half the difference centres the sprite on the row.
                drawThumb(ctx, img, size: sz, cellX: 74,
                          cellY: ry + (Self.starterRowH - TP.galCell) / 2, scale: 2)
            }
            let name = TPDexName(dex)
            // The widest of the ASCII names still clears the row's right edge
            // at size 3, but a translated name can be wider per character
            // (Korean measures ~1.44x a Latin glyph -- see
            // kor_patch/FEASIBILITY.ko.md), so this measures the real width
            // rather than assuming 18px/character.
            let size = ctx.gfxTextWidth(name, 3) <= 240 ? 3 : 2
            ctx.gfxText(name, 150, TP.textTop(centeredOn: ry + Self.starterRowH / 2, size: size),
                        size, UI.ink)
        }

        guard Self.starterPageCount > 1 else { return }
        let dotsX = TP.cx - CGFloat(Self.starterPageCount - 1) * 13
        for i in 0..<Self.starterPageCount {
            let cx = dotsX + CGFloat(i) * 26
            if i == starterPage { ctx.fillCircle(cx, 400, 5, UI.ink) }
            else { ctx.strokeCircle(cx, 400, 4, UI.ink) }
        }
    }

    // MARK: - Input

    /// Port of the firmware's `handleTouch` gesture split. Upstream measures in
    /// its own 466px space and so does this, which keeps the thresholds — 80px
    /// to swipe, 40px to still count as a tap — meaning the same thing on a
    /// phone as on the round panel.
    ///
    /// Two departures from upstream's absolute-pixel classification, both for
    /// the watch, where the panel is small enough that a quick flick travels
    /// only a handful of physical points before the touch ends:
    /// swipes are measured on the drag's *predicted* end point (which extends
    /// a fast flick along its release velocity), and the off-axis limit is a
    /// ratio of the swipe's own length rather than upstream's flat 70px, so a
    /// slightly diagonal thumb-flick still counts. Taps stay on the actual
    /// end point — a tap has no velocity to speak of, so predicted == actual.
    ///
    /// The duration limits upstream also applies (800ms to swipe, 1500ms to tap)
    /// are dropped: they exist to stop a resting finger on a capacitive panel
    /// from registering, which is not a failure mode here.
    private func onGesture(from: CGPoint, to: CGPoint, predicted: CGPoint) {
        let dx = to.x - from.x, dy = to.y - from.y
        // On a tap-only screen every gesture is the tap it started as, however
        // far SwiftUI thinks the finger travelled. A second finger landing
        // mid-drag relocates the gesture and reports a jump of hundreds of
        // points, which the thresholds below would read as a deliberate swipe;
        // in a minigame that is a two-finger tap, not a swipe, and the tap it
        // started as is the one the player meant.
        guard swipeAllowed else {
            onTap(from)
            return
        }
        let pdx = predicted.x - from.x, pdy = predicted.y - from.y
        if abs(pdx) > 80, abs(pdx) > abs(pdy) * 1.4 {
            onSwipe(pdx > 0 ? 1 : -1)
        } else if abs(pdy) > 80, abs(pdy) > abs(pdx) * 1.4 {
            onSwipeV(pdy > 0 ? 1 : -1)
        } else if abs(dx) < 40, abs(dy) < 40 {
            onTap(from)
        }
    }

    /// Horizontal swipe: pages the stat card, or opens and pages the Pokedex.
    private func onSwipe(_ dir: Int) {
        let pet = model.pet
        if pet.awaitingStarter {
            // The picker is the one pre-game screen with pages to turn.
            starterPage = min(max(starterPage + (dir > 0 ? -1 : 1), 0),
                              Self.starterPageCount - 1)
            return
        }
        guard swipeAllowed else { return }

        if screen == .card {           // left advances, matching upstream
            cardPage = min(max(cardPage + (dir > 0 ? -1 : 1), 0), cardPageCount - 1)
            return
        }

        if screen == .idle {
            guard pet.ceremony == TPCeremony.none, choice == .none else { return }
            screen = .gallery
            galleryPage = 0
            galleryDetail = 0
            galleryFilter = 0
            return
        }
        if galleryDetail != 0 {          // in detail: page between portrait and entry
            TPCryPlayer.shared.stop()    // leaving page 0 -- its button goes with it
            galleryDetailPage = min(max(galleryDetailPage + (dir > 0 ? -1 : 1), 0), 1)
            return
        }
        // Swiping left advances a page; backing off page 0 leaves the gallery.
        let next = galleryPage - dir
        if next < 0 {
            screen = .idle
            return
        }
        galleryPage = min(next, galleryPageCount() - 1)
    }

    /// Screens that are tap-only: a swipe here must do nothing rather than
    /// fall through to the gallery/card/settings navigation below. Upstream
    /// gates its own onSwipe/onSwipeV the same way (`if (gameOpen || sackOpen
    /// || battleOpen || gameMenuOpen) return`). Without this a stray swipe --
    /// and SwiftUI reports a wild translation the moment a second finger
    /// lands, so two-finger tapping in a minigame produces them constantly --
    /// kicked the player straight out of whatever they were playing.
    private var swipeAllowed: Bool {
        switch screen {
        case .game, .sack, .battle:
            return false
        default:
            return !gameMenuOpen && !TPBattle.shared.wildPromptActive
        }
    }

    /// Vertical swipe: up opens the stat card and closes it again, down opens
    /// settings — upstream's clock screen, minus the clock.
    private func onSwipeV(_ dir: Int) {
        let pet = model.pet
        if pet.awaitingStarter { return }
        guard swipeAllowed else { return }
        if screen == .gallery {
            galleryDetail = 0
            screen = .idle
            return
        }
        if screen == .card {
            if dir < 0 { screen = .idle }   // up closes
            return
        }
        if screen == .settings {
            screen = .idle
            return
        }
        guard pet.ceremony == TPCeremony.none, choice == .none,
              model.millis >= confirmUntil, model.millis >= feedMenuUntil else { return }
        if dir > 0 {                        // down: settings
            screen = .settings
            return
        }
        guard !pet.isEgg else { return }    // up: the stat card
        screen = .card
        cardPage = 0
    }

    private func onTap(_ p: CGPoint) {
        switch screen {
        case .gallery:  galleryTap(p)
        case .card:     cardTap(p)
        case .sack:     sackTap(p)
        case .keyboard: keyboardTap(p)
        case .settings: settingsTap(p)
        case .game:     gameTap(p)
        case .idle:     onIdleTap(p)
        case .battle:   battleTap(p)
        }
    }

    /// Port of upstream's card tap handler: the name area renames on page 0,
    /// the sort button/page arrows work the box on page 3, the train button
    /// opens the sack on page 4, and tapping the "tap: back" hint at the
    /// bottom (TP.cardBackHint) closes the card -- swiping up (onSwipeV)
    /// still works too. Upstream's is a plain `else { cardOpen = false; }`
    /// covering the *whole* rest of the page, which read as "tap: back" being
    /// decorative while the entire card was secretly one big close button --
    /// a stray tap anywhere (mid-swipe, reading a page, right before hitting
    /// the wild-battle button) closed it. Narrowing the hit area to the hint
    /// itself keeps the discoverable tap-to-close affordance without that.
    private func cardTap(_ p: CGPoint) {
        if cardPage == 0, p.y < 84 {
            screen = .keyboard
            tph_set(model.pet.nick)     // the automaton owns the draft now
            kbSync()
            return
        }
        if cardPage == 3 {
            let pet = model.pet
            if p.x >= 302, p.x <= 408, p.y >= 62, p.y <= 90 {
                pet.cycleBoxSort()
                boxPage = 0
                return
            }
            let pages = pet.boxPageCount(withRowsPerPage: 5)
            if p.x >= 76, p.x <= 170, p.y >= 330, p.y <= 368, boxPage > 0 {
                boxPage -= 1
                return
            }
            if p.x >= 296, p.x <= 390, p.y >= 330, p.y <= 368, boxPage + 1 < pages {
                boxPage += 1
                return
            }
        }
        if cardPage == 4, TP.wildBattleBtn.contains(p) {
            guard TPBattle.shared.canStart else { screen = .idle; return }
            battleReturnScreen = .card
            screen = .battle
            TPBattle.shared.start()
            return
        }
        if cardPage == 4, TP.trainBtn.contains(p) {
            let pet = model.pet
            guard !pet.isEgg, !pet.sleeping, pet.ceremony == TPCeremony.none else {
                screen = .idle
                return
            }
            screen = .sack
            model.startSack()
            return
        }
        if cardPage == 7 { expeditionCardTap(p); return }
        if TP.cardBackHint.contains(p) { screen = .idle }
    }

    private func galleryTap(_ p: CGPoint) {
        if galleryDetail != 0 {
            // The cry button is the one tappable thing inside the detail
            // view; the back hint (TP.galleryDetailBackHint) is the only
            // spot that closes it. Used to be "everywhere else" -- on a
            // small screen (watch especially) a near-miss on the cry button
            // used to bounce you all the way back out to the grid instead
            // of just not hitting the button.
            if galleryDetailPage == 0, Self.cryButtonRect.contains(p),
               TPCryPlayer.shared.hasCry(dex: galleryDetail) {
                // No tap SFX here on purpose -- it would overlap the cry
                // itself, which is the whole point of the button.
                TPCryPlayer.shared.play(dex: galleryDetail)
                return
            }
            if TP.galleryDetailBackHint.contains(p) {
                TPCryPlayer.shared.stop()
                galleryDetail = 0
            }
            return
        }
        if p.y < 46 {                    // the header is the way out
            screen = .idle
            return
        }
        if p.y >= 68, p.y < TP.galY {     // All/Raised/Caught filter row
            let f = Int((p.x - 74) / 106)
            if f >= 0, f < 3, p.x >= 74 + CGFloat(f) * 106, p.x <= 170 + CGFloat(f) * 106 {
                galleryFilter = f
                galleryPage = 0
            }
            return
        }
        let c = Int((p.x - TP.galX) / TP.galCell)
        let r = Int((p.y - TP.galY) / TP.galCell)
        guard c >= 0, c <= 3, r >= 0, r <= 3 else { return }
        let dex = galleryDexAt(galleryPage * 16 + r * 4 + c)
        guard dex > 0 else { return }
        galleryDetail = dex
        galleryDetailPage = 0
    }

    /// The fork's `GAME_MENU_TILES[5]`: Ball/Catch on row one, Memo/Clean on
    /// row two, Type spanning the full width on row three.
    private static let gameMenuTiles: [CGRect] = [
        CGRect(x: 88, y: 156, width: 138, height: 58),
        CGRect(x: 240, y: 156, width: 138, height: 58),
        CGRect(x: 88, y: 226, width: 138, height: 58),
        CGRect(x: 240, y: 226, width: 138, height: 58),
        CGRect(x: 94, y: 296, width: 278, height: 62),
    ]

    private func onIdleTap(_ p: CGPoint) {
        let pet = model.pet

        // Ported from ShadowEnemyx/TamaPoke ("Expanded") -- see
        // upstream-expanded/README.md. Checked ahead of everything else the
        // same way the fork's onTap does (gameMenuOpen, then the wild prompt,
        // then the expedition HUD chip, all before the normal idle buttons).
        if gameMenuOpen {
            let tiles = Self.gameMenuTiles
            if let i = tiles.firstIndex(where: { $0.contains(p) }) {
                gameMenuOpen = false
                gameMode = i
                screen = .game
                switch i {
                case 0: model.startBallGame()
                case 1: model.startCatchGame()
                case 2: model.startMemoGame()
                case 3: model.startCleanGame()
                default: model.startTypeGame()
                }
            } else {
                gameMenuOpen = false
            }
            return
        }
        if TPBattle.shared.wildPromptActive {
            if p.x >= 93, p.x <= 373, p.y >= 226, p.y <= 270 {
                TPBattle.shared.acceptWildPrompt()
                battleReturnScreen = .idle
                screen = .battle
            } else if p.x >= 93, p.x <= 373, p.y >= 278, p.y <= 322 {
                TPBattle.shared.dismissWildPrompt()
                model.playSfx(.tap)
            }
            return
        }
        if TPPet.shared.expeditionHudState != 0, TP.expeditionHud.contains(p) {
            screen = .card
            cardPage = 7
            model.playSfx(.tap)
            return
        }

        if pet.awaitingStarter {
            if Self.starterLangPill.contains(p) {
                TPSetLanguage((TPLanguage() + 1) % UInt8(Self.langCodes.count))
                model.playSfx(.tap)
                return
            }
            let first = starterPage * Self.starterRowsPerPage
            let last = min(first + Self.starterRowsPerPage, Int(TPStarterCount()))
            for slot in first..<last {
                let ry = Self.starterRowY(slot - first)
                if p.x >= 70, p.x <= 396, p.y >= ry, p.y <= ry + Self.starterRowH {
                    pet.chooseStarter(TPStarterDex(slot))
                    model.playSfx(.tap)
                    return
                }
            }
            return
        }

        // A decision dialog swallows the tap whether or not it hit an option,
        // and closes either way — same as upstream.
        if choice != .none {
            if TP.choiceAction.contains(p) {
                if choice == .evolve {
                    // pet.evolve() itself already no-ops when a stat has
                    // dropped back under 40 (or the pet fell asleep) since
                    // the button first appeared -- give an explicit "denied"
                    // cue in that case rather than letting the dialog just
                    // vanish with nothing happening.
                    if pet.canEvolveNow { pet.evolve() } else { model.playSfx(.deny) }
                } else {
                    pet.startFarewell()
                }
            } else if TP.choiceKeep.contains(p) {
                if choice == .evolve { pet.declineEvolve() } else { pet.declineFarewell() }
            }
            choice = .none
            return
        }

        // The release confirmation swallows the tap and closes either way.
        if model.millis < confirmUntil {
            if TP.releaseYes.contains(p) { pet.release() }
            confirmUntil = 0
            return
        }

        if pet.ceremony != TPCeremony.none { return }  // no buttons during a ceremony

        if model.millis < feedMenuUntil {
            if p.y >= 288, p.y <= 352, p.x >= 101, p.x <= 365 {
                let item = Int((p.x - 101) / 66)
                if item == 3 { pet.feedCandy() } else { pet.feedBerry(UInt8(item)) }
                model.playSfx(.eat)
            }
            feedMenuUntil = 0
            return
        }

        if pet.isEgg {
            pet.eggTap()
            model.playSfx(.tap)
            return
        }

        // The evolve CTA opens a dialog; the runaway CTA has no dialog upstream,
        // it just leaves. Both are checked before the action buttons because they
        // are drawn over the scene, above the bottom panel.
        if pet.wantsEvolveButton, TP.evoBtn.contains(p) {
            choice = .evolve
            return
        }
        if TP.farBtn.contains(p) {
            if pet.canRunawayNow { pet.startRunaway(); return }
            if pet.wantsFarewellButton {
                choice = .farewell
                return
            }
        }

        for (i, b) in Self.buttons.enumerated() {
            let dx = p.x - b.x, dy = p.y - b.y
            guard dx * dx + dy * dy <= 36 * 36 else { continue }   // BTN_HIT
            if pet.sleeping && i != 2 { return }
            model.playSfx(.tap)
            switch i {
            case 0: feedMenuUntil = model.millis + 6000
            case 1:
                // Upstream's play button opens a Ball/Catch picker (the fork
                // adds Catch alongside Ball -- see upstream-expanded/README.md);
                // playWithPet is the separate console-command path.
                guard !pet.isEgg, !pet.sleeping, pet.ceremony == TPCeremony.none else { return }
                gameMenuOpen = true
            case 2: pet.toggleLight()
            // Upstream washes the creature when the bath *finishes*, not here,
            // so the suds play over a still-dirty creature as they should.
            default: model.startBath()
            }
            return
        }

        // inPetZone(): tapping the creature pets it
        if p.x > 110, p.x < 356, p.y > 95, p.y < 310 {
            pet.caress()
            if !pet.sleeping { model.playSfx(.heart) }
        }
    }
}
