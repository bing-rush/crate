// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Where playback stands, as an object of its own: the model sets it four
/// times a second while something plays, and only the views that show
/// the time observe it (the slider and its figures, the practice panel's
/// playhead, the lyrics' current line). Published by the model itself,
/// every tick redrew everything that observes the model, the grid and
/// the track list included: about a tenth of a core while playing, with
/// a small library and the window open (measured, release build: 10.8 %
/// against 1.0 % with the window closed).
@MainActor
final class PlayClock: ObservableObject {
    @Published var time: TimeInterval = 0
}
