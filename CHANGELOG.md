# Changelog

## v2.0.0 — Initial public release

Four modules, all toggleable from a tabbed config window (`/nse`):

- **Past Reminders** — greys out past-due reminder lines instead of deleting them; highlights the next upcoming reminder's timer in yellow.
- **On Deck** — new cooldown icon panel with active countdown in center, upcoming on the left, "use now" stack on the right. Horizontal and vertical layouts, optional NSRT icon/bar/text suppression.
- **Voice** — per-source TTS voice overrides (personal vs raid-assigned) and volume boost beyond the 100 API cap via layered playback.
- **On You** — full-screen flash when DBM announces an ability targeting you. Live enumeration of DBM's spell library by raid tier, per-spell opt-in with custom message text.

Module-level enable toggles with a dimming mask when off. Custom-built UI with Poppins typography, dark theme, styled thin scrollbar, auto-sized dropdowns that flip direction if they'd overflow the config window.
